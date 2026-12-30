// A button on a notification runs here, without the mail window. All abilities
// of the app share a process, so with the app open the native module hands the
// button to the window, and otherwise it opens the mail store for it. Once the
// change is saved the ability leaves the screen, and it ends once the server
// has the change. The system ends a process with its last ability, and suspends
// one in the background unless it asked for more time while it was in front.

import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import flectar from 'libflectar_mail_ohos.so';
import { setBadge, storedActionToken, withdrawNotifications } from '../common/NotificationPublisher';

const LOG_TAG = 'FlectarOhos';

interface ButtonBridge {
  withdrawNotifications: (ids: string) => void;
  setBadge: (count: number) => void;
}

interface FlectarButtons {
  respondNotification?: (payload: string, bridge: ButtonBridge) => Promise<boolean>;
  finishNotifications?: (wait: boolean) => Promise<boolean>;
  stopNotifications?: () => Promise<boolean>;
}

// How long a new ability may take to come to the front.
const FRONT_LIMIT_MS = 2000;
const FRONT_LOOK_MS = 50;

export default class NotificationActionAbility extends UIAbility {
  // Buttons pressed one after the other reach the same ability, which ends
  // with the last.
  private running: number = 0;
  // The ones not saved yet, for which the ability stays on the screen.
  private saving: number = 0;
  private inFront: boolean = false;
  // The request for time in the background, one for all buttons.
  private delay: number | undefined = undefined;

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handle(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handle(want);
  }

  onForeground(): void {
    this.inFront = true;
    if (this.running > 0 && this.saving === 0) {
      this.leaveScreen();
    }
  }

  onBackground(): void {
    this.inFront = false;
  }

  private async handle(want: Want): Promise<void> {
    this.running++;
    this.saving++;
    let done = false;
    try {
      done = await this.respond(want);
    } catch (error) {
      this.failed('a notification button failed', error as BusinessError);
    }
    if (!done) {
      try {
        await this.openApp(want);
      } catch (error) {
        this.failed('the app could not open for a button', error as BusinessError);
      }
    }
    this.saving--;
    try {
      await this.finish();
    } catch (error) {
      this.failed('the mail store could not close', error as BusinessError);
    }
    this.running--;
    if (this.running === 0) {
      this.giveBackTime();
      this.context.terminateSelf().catch((error: BusinessError): void => {
        this.failed('the button ability could not end', error);
      });
    }
  }

  private failed(what: string, error: BusinessError): void {
    hilog.error(0x0000, LOG_TAG, '%{public}s: %{public}d %{public}s', what, error.code ?? 0,
      error.message ?? '');
  }

  // Waits for the server only off the screen and with time to do so. Without,
  // the change goes out with the next check or the next start.
  private async finish(): Promise<void> {
    // The system gives time only to an app in front.
    for (let waited = 0; !this.inFront && this.delay === undefined && waited < FRONT_LIMIT_MS;
      waited += FRONT_LOOK_MS) {
      await new Promise<void>((resolve: () => void): void => {
        setTimeout(resolve, FRONT_LOOK_MS);
      });
    }
    if (this.saving > 0) {
      // The last one saved closes the store for all.
      return;
    }
    const wait = await this.leaveScreen();
    await (flectar as FlectarButtons).finishNotifications?.(wait);
  }

  // Whether the ability is off the screen and may go on there.
  private async leaveScreen(): Promise<boolean> {
    this.askForTime();
    if (this.delay === undefined) {
      return false;
    }
    if (!this.inFront) {
      return true;
    }
    try {
      await this.context.moveAbilityToBackground();
      return true;
    } catch (error) {
      this.failed('the button ability could not leave the screen', error as BusinessError);
      return !this.inFront;
    }
  }

  // At most three minutes at once, or one with a low battery, and ten in a day.
  // The system calls back six seconds before the end.
  private askForTime(): void {
    if (this.delay !== undefined) {
      return;
    }
    try {
      this.delay = backgroundTaskManager.requestSuspendDelay('send a change to the mail server',
        (): void => {
          this.timeEnds();
        }).requestId;
    } catch (error) {
      this.failed('no time in the background for a button', error as BusinessError);
    }
  }

  private async timeEnds(): Promise<void> {
    try {
      await (flectar as FlectarButtons).stopNotifications?.();
    } catch (error) {
      this.failed('the mail store could not close', error as BusinessError);
    }
    this.giveBackTime();
  }

  private giveBackTime(): void {
    const id = this.delay;
    if (id === undefined) {
      return;
    }
    this.delay = undefined;
    try {
      backgroundTaskManager.cancelSuspendDelay(id);
    } catch (error) {
      this.failed('the time in the background could not end', error as BusinessError);
    }
  }

  // Whether the button is dealt with.
  private async respond(want: Want): Promise<boolean> {
    const payload = want.parameters?.['flectar_payload'];
    const token = want.parameters?.['flectar_action_token'];
    const stored = await storedActionToken(this.context);
    if (typeof payload !== 'string' || stored.length === 0 || token !== stored) {
      hilog.warn(0x0000, LOG_TAG, 'a notification button without the token');
      return true;
    }
    const module = flectar as FlectarButtons;
    if (module.respondNotification === undefined) {
      return false;
    }
    const bridge: ButtonBridge = {
      withdrawNotifications: (ids: string): void => {
        withdrawNotifications(ids);
      },
      setBadge: (count: number): void => {
        setBadge(count);
      },
    };
    return await module.respondNotification(payload, bridge);
  }

  // The app takes the button as it opens, which it did for every button
  // before this ability.
  private async openApp(want: Want): Promise<void> {
    await this.context.startAbility({
      bundleName: this.context.abilityInfo.bundleName,
      abilityName: 'EntryAbility',
      parameters: want.parameters,
    });
  }
}

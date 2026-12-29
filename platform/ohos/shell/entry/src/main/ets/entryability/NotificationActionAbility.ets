// A button on a notification runs here, without the mail window. All abilities
// of the app share a process, so with the app open the native module hands the
// button to the window, and otherwise it opens the mail store for it.

import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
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
}

export default class NotificationActionAbility extends UIAbility {
  // Buttons pressed one after the other reach the same ability, which ends
  // with the last.
  private running: number = 0;

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handle(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handle(want);
  }

  private async handle(want: Want): Promise<void> {
    this.running++;
    try {
      if (!await this.respond(want)) {
        await this.openApp(want);
      }
    } catch (error) {
      hilog.error(0x0000, LOG_TAG, 'a notification button failed: %{public}s',
        (error as BusinessError).message ?? '');
    }
    this.running--;
    if (this.running === 0) {
      this.context.terminateSelf().catch((error: BusinessError): void => {
        hilog.error(0x0000, LOG_TAG, 'the button ability could not end: %{public}d', error.code);
      });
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

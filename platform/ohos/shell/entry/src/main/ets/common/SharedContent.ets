// What other apps shared, kept until the native module can take it.

import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_TAG = 'FlectarOhos';
// The AppStorage key of the shares waiting for the native module, as JSON.
export const SHARED_CONTENTS = 'flectarSharedContents';
// As many as the composer keeps waiting (MAX_PENDING_LINKS in
// src/mailto_links.rs), so a flood of launches can't grow the queue.
const MAX_WAITING_SHARES = 16;

export interface SharedContent {
  subject: string;
  text: string;
  // The files' addresses. Nothing opens them before the message asks for
  // their copies.
  files: string[];
}

// Keep a share until the native module can take it.
export function keepSharedContent(json: string): void {
  const waiting = AppStorage.get<string[]>(SHARED_CONTENTS) ?? [];
  if (waiting.length >= MAX_WAITING_SHARES) {
    hilog.warn(0x0000, LOG_TAG, 'share dropped, %{public}d already waiting', waiting.length);
    return;
  }
  AppStorage.setOrCreate(SHARED_CONTENTS, waiting.concat([json]));
}

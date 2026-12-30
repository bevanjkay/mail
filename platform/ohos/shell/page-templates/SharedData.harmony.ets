// What another app shared, read with HarmonyOS's Share Kit.
// `build-hap.sh` picks this module for SCAN_KIT=harmony builds; OpenHarmony
// has no Share Kit and gets SharedData.openharmony.ets.
import { Want } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { SharedContent } from '../common/SharedContent';

export async function readShared(want: Want): Promise<SharedContent> {
  const shared: SharedContent = { subject: '', text: '', files: [] };
  const data = await systemShare.getSharedData(want);
  for (const record of data.getRecords()) {
    const uri = record.uri ?? '';
    if (uri.length > 0) {
      if (shared.files.indexOf(uri) < 0) {
        shared.files.push(uri);
      }
    }
    // A text or a link, whose title is that of the page it came from, or a text
    // that goes with a file, whose title is the file's.
    const content = record.content ?? '';
    if (content.length > 0) {
      shared.text += (shared.text.length > 0 ? '\n' : '') + content;
      if (shared.subject.length === 0 && uri.length === 0) {
        shared.subject = record.title ?? '';
      }
    }
  }
  return shared;
}

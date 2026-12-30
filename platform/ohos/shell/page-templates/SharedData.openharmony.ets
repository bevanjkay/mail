// What another app shared, read from the Want itself, as OpenHarmony has no
// Share Kit. `build-hap.sh` picks this module for SCAN_KIT=openharmony builds.
import { Want, wantConstant } from '@kit.AbilityKit';
import { SharedContent } from '../common/SharedContent';

// The share sheet's key for a shared text. OpenHarmony documents only the
// title's and the files'.
const TEXT = 'ohos.extra.param.key.share_text';

export async function readShared(want: Want): Promise<SharedContent> {
  const shared: SharedContent = { subject: '', text: '', files: [] };
  const text = want.parameters?.[TEXT];
  if (typeof text === 'string') {
    shared.text = text;
  }
  const title = want.parameters?.[wantConstant.Params.CONTENT_TITLE_KEY];
  if (typeof title === 'string') {
    shared.subject = title;
  }
  // One address, or a list of them.
  const stream = want.parameters?.[wantConstant.Params.PARAMS_STREAM];
  const addresses: Object[] = Array.isArray(stream) ? stream as Object[] : [stream as Object];
  for (const address of addresses) {
    if (typeof address === 'string' && address.length > 0 && shared.files.indexOf(address) < 0) {
      shared.files.push(address);
    }
  }
  return shared;
}

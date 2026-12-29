import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { QR_PHOTO } from '../common/QrScan';

const LOG_TAG = 'FlectarOhos';
// The page may open again in one process, whose copies are then in use.
let swept: boolean = false;

// Delete the copies that an earlier process left when it was ended, which are
// pasted pictures, photos of a QR code, and picked or dropped files. Called
// before this process makes any. The files are listed at once, so that the
// list never holds a new copy.
export function sweepCache(cacheDir: string): void {
  if (swept) {
    return;
  }
  swept = true;
  const left: string[] = [];
  for (const name of filesIn(cacheDir)) {
    if ((name.startsWith('clipboard-image-') && name.endsWith('.png')) || name.startsWith(QR_PHOTO)) {
      left.push(`${cacheDir}/${name}`);
    }
  }
  for (const name of filesIn(`${cacheDir}/imports`)) {
    left.push(`${cacheDir}/imports/${name}`);
  }
  for (const path of left) {
    fileIo.unlink(path).catch((error: BusinessError): void => {
      hilog.error(0x0000, LOG_TAG, 'an old copy could not be removed: %{public}d', error.code);
    });
  }
}

function filesIn(directory: string): string[] {
  try {
    return fileIo.accessSync(directory) ? fileIo.listFileSync(directory) : [];
  } catch (error) {
    hilog.error(0x0000, LOG_TAG, 'old copies could not be listed: %{public}d',
      (error as BusinessError).code);
    return [];
  }
}

// Copy `sourceFd` into a newly created `destinationPath`, stopping as soon
// as more than `maxBytes` arrive. Provider URIs can report a small size and
// still stream more, so the cap is enforced on the bytes actually copied.
export async function copyFileBounded(
  sourceFd: number, destinationPath: string, maxBytes: number): Promise<number> {
  const target = await fileIo.open(
    destinationPath,
    fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    const chunk = new ArrayBuffer(256 * 1024);
    let total = 0;
    while (true) {
      const read = await fileIo.read(sourceFd, chunk);
      if (read <= 0) {
        return total;
      }
      if (total + read > maxBytes) {
        throw new Error('File exceeds the transfer limit.');
      }
      let written = 0;
      while (written < read) {
        const remaining = read - written;
        const buffer = written === 0 ? chunk : chunk.slice(written, read);
        const count = await fileIo.write(target.fd, buffer, { length: remaining });
        if (count <= 0) {
          throw new Error('Could not write the copied file.');
        }
        written += count;
      }
      total += read;
    }
  } finally {
    await fileIo.close(target);
  }
}

import { sha256 } from '@noble/hashes/sha256';

// The verified endpoint appends the SHA-256 of the preceding bytes to the body.
// This works on the device's plain HTTP origin, where Web Crypto may be unavailable.
export type DownloadProgress = { received: number; total: number; bytesPerSecond: number };

export async function verifiedDownload(path: string, progress: (value: DownloadProgress) => void, status: (message: string) => void): Promise<{ digest: string; compressed: boolean }> {
  const response = await fetch(`/verified${path}`, { cache: 'no-store' });
  if (!response.ok) throw new Error((await response.text()).trim() || `HTTP ${response.status}`);
  const length = Number(response.headers.get('Content-Length'));
  if (!Number.isSafeInteger(length) || length < 32) throw new Error('下载长度无效。');
  const disposition = response.headers.get('Content-Disposition') ?? '';
  const filename = /^attachment;\s*filename="([A-Za-z0-9_.-]+)"$/i.exec(disposition)?.[1];
  if (!filename) throw new Error('下载文件名无效。');
  if (!response.body) throw new Error('浏览器不支持流式下载。');
  const bytes = new Uint8Array(length);
  const reader = response.body.getReader();
  const started = performance.now();
  let lastUpdate = started;
  let received = 0;
  progress({ received, total: length, bytesPerSecond: 0 });
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value.length > length - received) throw new Error('下载长度不匹配。');
      bytes.set(value, received);
      received += value.length;
      const now = performance.now();
      if (now - lastUpdate >= 250 || received === length) {
        progress({ received, total: length, bytesPerSecond: received * 1000 / Math.max(1, now - started) });
        lastUpdate = now;
      }
    }
  } catch (error) {
    await reader.cancel().catch(() => {});
    throw error;
  } finally {
    reader.releaseLock();
  }
  if (received !== length) throw new Error('下载长度不匹配。');
  const data = bytes.subarray(0, length - 32);
  status('下载完成，正在校验 SHA-256。');
  // Allow the browser to paint the status before the synchronous hash calculation.
  await new Promise<void>(resolve => setTimeout(resolve, 0));
  const actual = sha256(data);
  if (!actual.every((byte, i) => byte === bytes[length - 32 + i])) throw new Error('SHA-256 校验失败，请重新下载。');
  const compress = path === '/backup.tar' && typeof CompressionStream !== 'undefined';
  let file = new Blob([data], { type: 'application/octet-stream' });
  if (compress) {
    status('SHA-256 校验通过，正在浏览器中压缩 TAR，请保持页面打开。');
    file = await new Response(file.stream().pipeThrough(new CompressionStream('gzip'))).blob();
  }
  const url = URL.createObjectURL(file);
  const link = document.createElement('a');
  link.href = url;
  link.download = compress ? `${filename}.gz` : filename;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
  return { digest: Array.from(actual, byte => byte.toString(16).padStart(2, '0')).join(''), compressed: compress };
}

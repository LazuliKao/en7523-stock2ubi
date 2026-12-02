import { LZMA } from 'lzma/src/lzma-d.js';
import { sha256 } from '@noble/hashes/sha256';
import { bytesToHex } from '@noble/hashes/utils';
import { knownEnvironments } from './defenv-index';

// A raw U-Boot binary does not carry a general default_environment index.
const bl33Uuid = 'd6d0eea7fcead54b97829934f234b6e4';
const maxFip = 4 * 1024 * 1024;
const maxOutput = 4 * 1024 * 1024;
const maxDictionary = 16 * 1024 * 1024;
const marker = new TextEncoder().encode('ipaddr=');
const text = new TextDecoder('ascii', { fatal: true });
const utf8 = new TextDecoder('utf-8', { fatal: true });

export interface ExtractedEnvironment {
  entries: string[];
  offset: number;
  length: number;
  matches?: readonly string[];
}

function fail(message: string): never { throw new Error(message); }

function bl33(fip: Uint8Array): Uint8Array {
  if (fip.length < 56 || fip.length > maxFip) fail('FIP 大小不受支持');
  const view = new DataView(fip.buffer, fip.byteOffset, fip.byteLength);
  if (view.getUint32(0, true) !== 0xaa640001) fail('FIP 文件头无效');
  let found: Uint8Array | undefined;
  let terminated = false;
  const ranges: [number, number][] = [];
  for (let at = 16; at + 40 <= fip.length && at < 16 + 40 * 128; at += 40) {
    const uuid = fip.subarray(at, at + 16);
    if (uuid.every(byte => byte === 0)) {
      terminated = true;
      if (ranges.some(([start]) => start < at + 40)) fail('FIP 数据与目录重叠');
      break;
    }
    const start64 = view.getBigUint64(at + 16, true);
    const size64 = view.getBigUint64(at + 24, true);
    if (size64 === 0n || start64 > BigInt(fip.length) || size64 > BigInt(fip.length) - start64) fail('FIP 条目越界');
    const start = Number(start64), end = start + Number(size64);
    if (ranges.some(([a, b]) => start < b && a < end)) fail('FIP 条目重叠');
    ranges.push([start, end]);
    const id = Array.from(uuid, byte => byte.toString(16).padStart(2, '0')).join('');
    if (id === bl33Uuid) {
      if (found) fail('FIP 存在多个 BL33');
      found = fip.subarray(start, end);
    }
  }
  if (!terminated || !found) fail('未找到有效的 FIP 目录或 BL33');
  return found;
}

async function decompress(input: Uint8Array): Promise<Uint8Array> {
  if (input.length < 18) fail('BL33 LZMA 数据过短');
  const view = new DataView(input.buffer, input.byteOffset, input.byteLength);
  const dictionary = view.getUint32(1, true);
  const size = view.getBigUint64(5, true);
  if (input[0]! >= 225 || dictionary > maxDictionary || size === 0n || size > BigInt(maxOutput))
    fail('不支持的 LZMA 属性、字典或解压大小');
  const output = await new Promise<number[] | string>((resolve, reject) => {
    LZMA.decompress(input, (data, error) => error || data === null ? reject(new Error('BL33 LZMA 解压失败')) : resolve(data));
  });
  if (!Array.isArray(output) || output.length !== Number(size)) fail('BL33 解压长度或格式不匹配');
  return Uint8Array.from(output);
}

export function extractEnvironment(image: Uint8Array): ExtractedEnvironment {
  const known: ExtractedEnvironment[] = [];
  const markers = [...new Set(knownEnvironments.map(([first]) => first))];
  for (const first of markers) {
    const prefix = new TextEncoder().encode(first);
    const variants = knownEnvironments.filter(([name]) => name === first);
    for (let start = image.indexOf(prefix[0]!); start >= 0; start = image.indexOf(prefix[0]!, start + 1)) {
      if (!prefix.every((byte, i) => image[start + i] === byte)) continue;
      for (const [, length, digest, names] of variants) {
        if (start + length > image.length || image[start + length - 1] !== 0 || image[start + length - 2] !== 0) continue;
        const bytes = image.subarray(start, start + length);
        if (bytesToHex(sha256(bytes)) !== digest) continue;
        const entries = utf8.decode(bytes.subarray(0, length - 2)).split('\0');
        known.push({ entries, offset: start, length, matches: names });
      }
    }
  }
  if (known.length > 1) fail('发现多个已知环境数据块，无法确定 U-Boot 使用哪一个');
  if (known.length === 1) return known[0]!;

  // Retain the earlier heuristic for unknown HL202 builds, clearly marked as
  // a candidate: ipaddr may occur after the real start of the environment.
  const candidates: ExtractedEnvironment[] = [];
  for (let start = 0; start <= image.length - marker.length; start++) {
    if (!marker.every((byte, i) => image[start + i] === byte)) continue;
    // The recognized text-file environment starts at this marker; reject a
    // marker embedded in a larger printable string or variable value.
    if (start && image[start - 1]! >= 0x20 && image[start - 1]! <= 0x7e) continue;
    const entries: string[] = [];
    const names = new Set<string>();
    let pos = start;
    while (pos < image.length && pos - start < 65536) {
      const end = image.indexOf(0, pos);
      if (end < 0 || end - start >= 65536) break;
      if (end === pos) {
        if (['ipaddr', 'bootcmd', 'boot_ubi', '_firstboot', '_init_env', 'ethaddr_factory'].every(name => names.has(name))) candidates.push({ entries, offset: start, length: pos + 1 - start });
        break;
      }
      const bytes = image.subarray(pos, end);
      if (!bytes.every(byte => byte >= 0x20 && byte <= 0x7e)) break;
      const entry = text.decode(bytes);
      const equals = entry.indexOf('=');
      const name = entry.slice(0, equals);
      if (equals < 1 || !/^[A-Za-z0-9_.-]+$/.test(name) || names.has(name)) break;
      names.add(name);
      entries.push(entry);
      pos = end + 1;
    }
  }
  if (candidates.length !== 1) fail(candidates.length ? '发现多个环境候选，无法确定' : '未找到可识别的 HL202 默认环境');
  return candidates[0]!;
}

export async function extractFipEnvironment(fip: Uint8Array): Promise<ExtractedEnvironment> {
  return extractEnvironment(await decompress(bl33(fip)));
}

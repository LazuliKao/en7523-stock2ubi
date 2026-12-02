import { useEffect, useState } from 'preact/hooks';
import { Icon } from './components';
import { extractFipEnvironment } from './fip-env';

export function EnvExtractor({ file, onExtract }: { file?: File; onExtract: (entries: string[]) => void }) {
  const [result, setResult] = useState<string>();
  const [status, setStatus] = useState('');
  useEffect(() => {
    let cancelled = false;
    setResult(undefined);
    if (!file) { setStatus(''); return; }
    if (file.size > 4 * 1024 * 1024) { setStatus('提取失败：文件超过 4 MiB。'); return; }
    async function extract(selected: File) {
      setStatus('正在本地解析 FIP…');
      try {
        const bytes = new Uint8Array(await selected.arrayBuffer());
        const extracted = await extractFipEnvironment(bytes);
        if (cancelled) return;
        onExtract(extracted.entries);
        setResult(extracted.entries.join('\n') + '\n');
        setStatus(extracted.matches
          ? `已提取 ${extracted.entries.length} 项环境候选。`
          : `已提取 ${extracted.entries.length} 项环境候选（未匹配已知默认环境）。`);
      } catch (error) {
        if (!cancelled) setStatus(`提取失败：${error instanceof Error ? error.message : '未知错误'}`);
      }
    }
    void extract(file);
    return () => { cancelled = true; };
  }, [file, onExtract]);

  function save() {
    if (!result) return;
    const url = URL.createObjectURL(new Blob([result], { type: 'text/plain;charset=utf-8' }));
    const link = document.createElement('a');
    link.href = url;
    link.download = 'uboot-default-env.txt';
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  if (!file) return null;
  return <div class="env-extractor">
    <p role="status">{status}</p>
    {result && <details class="partition-list env-details">
      <summary>查看 U-Boot 默认环境候选<Icon name="chevron" /></summary>
      <div class="env-content">
        <textarea aria-label="提取结果" readOnly rows={12} value={result} />
        <button class="button" type="button" onClick={save}><Icon name="download" />下载环境文本</button>
      </div>
    </details>}
  </div>;
}

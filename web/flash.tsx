import type { TargetedSubmitEvent } from 'preact';
import { useEffect, useRef, useState } from 'preact/hooks';
import { Icon, Step } from './components';
import type { DeviceData } from './device';
import { EnvExtractor } from './env-extractor';

const bytes = new Intl.NumberFormat('en-US');

function FilePicker({ id, label, accept, hint, maxSize, plain, onFileChange }: {
  id: string;
  label: string;
  accept: string;
  hint: string;
  maxSize?: number;
  plain: boolean;
  onFileChange?: (file: File | undefined) => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [name, setName] = useState('');

  useEffect(() => {
    const updateName = () => setName(input.current?.files?.item(0)?.name ?? '');
    updateName();
    addEventListener('pageshow', updateName);
    return () => removeEventListener('pageshow', updateName);
  }, []);

  return (
    <div class="file-field">
      <label htmlFor={id}>{label}</label>
      <div class="file-picker">
        <input ref={input} id={id} name={id} type="file" accept={accept} aria-describedby={`${id}-help`}
          title={name || undefined} onChange={event => {
            const file = event.currentTarget.files?.item(0) ?? undefined;
            setName(file?.name ?? '');
            onFileChange?.(file);
          }} required />
        {!plain && <span class="file-display" aria-hidden="true">
          <span class="file-action">选择文件</span>
          <span class="file-name" data-selected={name ? '' : undefined}>{name || '未选择文件'}</span>
        </span>}
      </div>
      <small id={`${id}-help`}>{hint}{maxSize && <> · 最大 <span class="size">{bytes.format(maxSize)}</span> 字节</>}</small>
    </div>
  );
}

type Result = { state: 'busy' | 'ok' | 'error'; message: string };

export function FlashStep({ mode, limits, can_write_factory, plain, onFipChange, onEnvironment }: Pick<DeviceData, 'mode' | 'limits' | 'can_write_factory'> & { plain: boolean; onFipChange: (selected: boolean) => void; onEnvironment: (entries: string[]) => void }) {
  const [locked, setLocked] = useState(false);
  const [result, setResult] = useState<Result>();
  const [fipFile, setFipFile] = useState<File>();
  const submitted = useRef(false);

  async function submit(event: TargetedSubmitEvent<HTMLFormElement>) {
    event.preventDefault();
    if (mode || !limits || submitted.current) return;

    const fields = new FormData(event.currentTarget);
    const bl = fields.get('bl');
    const fip = fields.get('fip');
    if (!(bl instanceof File) || !(fip instanceof File) || !bl.size || !fip.size || bl.size > limits.bl || fip.size > limits.fip) {
      setResult({ state: 'error', message: '请选择两个非空镜像，且文件大小不得超过各自上限。' });
      return;
    }

    submitted.current = true;
    setLocked(true);
    setResult({ state: 'busy', message: '正在上传并写入，请保持设备通电。' });
    try {
      const image = new Blob([bl, fip], { type: 'application/octet-stream' });
      const headers = { 'X-BL-Length': String(bl.size), 'X-Write-Factory': fields.has('write-factory') ? '1' : '0' };
      const response = await fetch('/flash', { method: 'POST', headers, body: image });
      setResult({ state: response.ok ? 'ok' : 'error', message: await response.text() });
      if (response.status === 400 || response.status === 409 || response.status === 422) {
        submitted.current = false;
        setLocked(false);
      }
    } catch {
      setResult({ state: 'error', message: '连接已断开。请从 Telnet 核实写入状态。' });
    }
  }

  return (
    <Step id="bootstrap" number="02" title="刷入 U-Boot 引导">
      <p class="message warn"><Icon name="warning" /><span>写入会覆盖原厂引导，并可能覆盖 romfile 和 A 槽头部，请保持通电。完成后设备会自动重启进入 U-Boot Web 恢复。</span></p>
      <p class="message" id="mode">{mode}</p>
      <form id="flash" onSubmit={submit}>
        <fieldset id="inputs" disabled={locked}>
          <div class="file-grid">
            <FilePicker id="bl" label="BL1 + BL2" accept=".bin" hint="*bl1-preloader.bin" maxSize={limits?.bl} plain={plain} />
            <FilePicker id="fip" label="BL31 + U-Boot（FIP）" accept=".fip" hint="*bl31-uboot.fip" maxSize={limits?.fip} plain={plain} onFileChange={file => { onFipChange(!!file); setFipFile(file); }} />
          </div>
          <EnvExtractor file={fipFile} onExtract={onEnvironment} />
          {can_write_factory ? <div class="factory-option">
            <label class="factory-switch">
              <input type="checkbox" role={plain ? undefined : 'switch'} name="write-factory" defaultChecked disabled={!!mode || !limits} aria-describedby="factory-help" />
              自动转换并写入 factory 卷
            </label>
            <small id="factory-help">从本机原厂 reservearea 读取校准，随引导写入新 UBI；原校准分区保持不变。</small>
          </div> : !mode && <p class="message warn factory-option">未检测到可自动转换的原厂校准。若只写入引导，请先确认已保存可手动恢复的本机校准。</p>}
          <button class="button primary" type="submit" disabled={!!mode || !limits}><Icon name="flash" />写入引导并重启</button>
        </fieldset>
      </form>
      <p class="message" id="result" role="status" data-state={result?.state}>{result?.message}</p>
    </Step>
  );
}

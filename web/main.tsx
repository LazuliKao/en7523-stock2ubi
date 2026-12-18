import { render } from 'preact';
import { useCallback, useEffect, useRef, useState } from 'preact/hooks';
import { Icon, Step } from './components';
import { readDeviceData, type DeviceData, type Partition } from './device';
import { FlashStep } from './flash';
import { ThemePicker } from './theme';
import { verifiedDownload, type DownloadProgress } from './download';
import { recoveryNetwork, type RecoveryNetwork } from './recovery-network';
import './style.css';

const steps = [
  { id: 'backup', label: '原厂备份', icon: 'download' },
  { id: 'bootstrap', label: '刷入引导', icon: 'flash' },
  { id: 'recovery', label: 'Web 恢复', icon: 'recovery' },
] as const;

function StepNav() {
  const currentStep = () => steps.find(step => `#${step.id}` === location.hash)?.id ?? steps[0].id;
  const [current, setCurrent] = useState(currentStep);

  useEffect(() => {
    const update = () => setCurrent(currentStep());
    addEventListener('hashchange', update);
    return () => removeEventListener('hashchange', update);
  }, []);

  return (
    <nav class="rail" aria-label="迁移步骤">
      <p class="rail-label">迁移步骤</p>
      {steps.map(({ id, label, icon }) => (
        <a key={id} href={`#${id}`} aria-current={current === id ? 'location' : undefined}><Icon name={icon} />{label}</a>
      ))}
    </nav>
  );
}

const focusLink = (link: HTMLAnchorElement | null) => link?.focus();
type BackupChoice = 'requested' | 'skipped';

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${Math.floor(bytes)} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
}

function Download({ href, title, description, label, onLockedClick, focusOnUnlock, onClick, onDownload }: {
  href: string;
  title: string;
  description: string;
  label: string;
  onLockedClick?: () => void;
  focusOnUnlock?: boolean;
  onClick?: () => void;
  onDownload: (event: MouseEvent) => void;
}) {
  const action = <><Icon name="download" />{label}</>;
  return (
    <div class="download">
      <strong>{title}</strong>
      <p aria-live="polite">{description}</p>
      {onLockedClick
        ? <button class="button locked" type="button" onClick={onLockedClick}
            onKeyDown={event => {
              if (event.repeat && (event.key === 'Enter' || event.key === ' ')) event.preventDefault();
            }}>{action}</button>
        : <a class="button" href={href} download="" onClick={event => { onDownload(event); onClick?.(); }} ref={focusOnUnlock ? focusLink : undefined}>{action}</a>}
    </div>
  );
}

function BackupStep({ partitions, hl202, onFullBackup }: { partitions: Partition[]; hl202: boolean; onFullBackup: () => void }) {
  const [choice, setChoice] = useState<BackupChoice | null>(null);
  const [downloadStatus, setDownloadStatus] = useState('');
  const [downloadProgress, setDownloadProgress] = useState<DownloadProgress>();
  const downloading = useRef(false);
  async function download(event: MouseEvent) {
    event.preventDefault();
    if (downloading.current) return;
    const link = event.currentTarget as HTMLAnchorElement;
    downloading.current = true;
    try {
      setDownloadStatus('正在连接设备。完整备份可能需要较多浏览器内存。');
      setDownloadProgress(undefined);
      const result = await verifiedDownload(link.pathname, value => {
        setDownloadProgress(value);
        setDownloadStatus('正在下载到浏览器内存，请保持页面打开。');
      }, setDownloadStatus);
      const format = link.pathname === '/backup.tar' ? result.compressed ? '已在浏览器压缩为 TAR.GZ。' : '浏览器不支持压缩，已保留 TAR 格式。' : '';
      setDownloadStatus(`原始数据 SHA-256 校验通过：${result.digest}。${format}文件已交给浏览器保存。`);
      if (link.pathname === '/backup.tar' && result.compressed) onFullBackup();
    } catch (error) {
      setDownloadProgress(undefined);
      setDownloadStatus(`下载失败：${error instanceof Error ? error.message : '未知错误'}`);
    } finally {
      downloading.current = false;
    }
  }
  const clicks = useRef({ count: 0, started: 0 });
  const tapLocked = () => {
    const now = performance.now();
    const taps = clicks.current;
    if (!taps.count || now - taps.started > 2000) {
      taps.started = now;
      taps.count = 0;
    }
    if (++taps.count === 5) setChoice('skipped');
  };

  return (
    <Step id="backup" number="01" title={hl202 ? '下载原厂备份' : '下载 MTD 分区备份'}>
      <div class="downloads">
        <Download href="/backup.tar" title={hl202 ? '原厂分区备份' : '完整 MTD 备份'}
          description={hl202 ? `全部 ${partitions.length} 个 MTD 分区，包含本机出厂数据和配置。`
            : `按设备分区表导出全部 ${partitions.length} 个 MTD 分区。`} label="下载备份（TAR.GZ）"
          onDownload={download} onClick={hl202 ? () => setChoice('requested') : undefined} />
        {hl202 && <Download href="/factory.bin" title="本机校准数据" onLockedClick={choice ? undefined : tapLocked}
          focusOnUnlock={choice === 'skipped'}
          description={choice === 'requested' ? '刷引导前保存本机的 MAC 和校准数据（512 KiB）。'
            : choice === 'skipped' ? '已跳过 TAR 备份步骤，可以下载本机校准数据（512 KiB）。'
            : '请先点击「下载备份（TAR.GZ）」，再下载本机校准数据。'}
          label="下载校准文件" onDownload={download} />}
      </div>
      <p class="download-status" role="status">{downloadStatus}</p>
      {downloadProgress && <div class="download-progress">
        <progress max={downloadProgress.total} value={downloadProgress.received} aria-label="下载进度" />
        <span>{(downloadProgress.received / downloadProgress.total * 100).toFixed(1)}% · {formatBytes(downloadProgress.received)} / {formatBytes(downloadProgress.total)} · 平均 {formatBytes(downloadProgress.bytesPerSecond)}/s</span>
      </div>}
      <details class="partition-list">
        <summary>单独下载各分区 <Icon name="chevron" /></summary>
        <div class="table-wrap">
          <table>
            <thead><tr><th scope="col">MTD</th><th scope="col">分区</th><th scope="col">字节数</th><th scope="col">操作</th></tr></thead>
            <tbody>{partitions.map(({ index, name, size }) => (
              <tr key={index}><td>mtd{index}</td><td>{name}</td><td>{size}</td><td><a href={`/backup/${index}`} download="" onClick={download}>下载</a></td></tr>
            ))}</tbody>
          </table>
        </div>
      </details>
    </Step>
  );
}

function RecoveryStep({ network, selected }: { network?: RecoveryNetwork; selected: boolean }) {
  return (
    <Step id="recovery" number="03" title="进入 U-Boot Web 恢复">
      <ol class="handoff">
        <li>直连设备千兆网口，{network ? <>
          {network.serverip ? <>将电脑网卡设为 <code>{network.serverip}</code>，子网掩码设为 <code>{network.netmask}</code>，</> : <>将电脑网卡设为与设备同网段的可用地址，子网掩码设为 <code>{network.netmask}</code>，</>}
          再访问 <a href={`http://${network.ipaddr}/`}>{network.ipaddr}</a>。
        </> : selected ? <>请从所选 U-Boot 确认设备 IP 和子网掩码后访问恢复页面。</>
          : <>请先选择 U-Boot FIP，以获取恢复页面的网络地址。</>}</li>
        <li>若本页提示 <strong>factory 卷已写入</strong> 且 U-Boot 能挂接 UBI，可直接上传 HL202-DU-C UBI 版 <code>squashfs-sysupgrade.itb</code>。若未自动写入，先在「UBI 管理 → 写入卷」将本机校准文件 <code>*_factory.bin</code> 写入 <strong>factory</strong>，偏移和总大小留空。</li>
        <li>若 UBI 无法挂接，改用 <code>*-initramfs-recovery.bin</code> 初始化；重新初始化时需写入已备份的本机校准文件。</li>
      </ol>
    </Step>
  );
}

function App({ profile, partitions, mode, limits, can_write_factory }: DeviceData) {
  const [plain, setPlain] = useState(false);
  const [backupReady, setBackupReady] = useState(false);
  const [selectedFip, setSelectedFip] = useState(false);
  const [network, setNetwork] = useState<RecoveryNetwork>();
  const onFipChange = useCallback((selected: boolean) => { setSelectedFip(selected); setNetwork(undefined); }, []);
  const onEnvironment = useCallback((entries: string[]) => setNetwork(recoveryNetwork(entries)), []);
  const hl202 = profile === 'hl202_du_c';

  function removeTheme() {
    document.querySelectorAll('style, link[rel~="stylesheet"]').forEach(sheet => sheet.remove());
    delete document.documentElement.dataset.theme;
    setPlain(true);
  }

  return (
    <>
      <header class="bar">
        <div class="bar-inner">
          <span class="identity"><Icon name="device" />en7523-stock2ubi</span>
          {!plain && <ThemePicker />}
        </div>
      </header>
      <div class={hl202 ? 'layout' : 'layout layout-backup'}>
        {hl202 && <StepNav />}
        <main>
          <div class="intro">
            <div class="intro-copy">
              <h1>{hl202 ? 'HL202-DU-C 原厂 → OpenWrt' : '通用 MTD 备份'}</h1>
              <p>{hl202 ? '先备份本机数据，再刷入 U-Boot，并在恢复网页中完成安装。'
                : '当前设备没有匹配的迁移配置，仅提供只读分区备份。'}</p>
            </div>
            <div class="about">
              <p>项目源码：<a href="https://github.com/LazuliKao/en7523-stock2ubi" target="_blank" rel="noopener noreferrer">LazuliKao/en7523-stock2ubi</a></p>
              <a class="about-theme" href="https://github.com/LazuliKao/luci-theme-fluent" target="_blank" rel="noopener noreferrer">获取同款 LuCI 主题</a>
              <p id="plain-style" class="about-plain">
                {plain ? <small>已切换为原始样式，刷新页面可恢复主题。</small>
                  : <a href="#plain-style" onClick={event => {
                    event.preventDefault();
                    removeTheme();
                  }}>不喜欢这个主题？</a>}
              </p>
            </div>
          </div>
          <BackupStep partitions={partitions} hl202={hl202} onFullBackup={() => setBackupReady(true)} />
          {hl202 && <>
            <FlashStep mode={mode} limits={limits} can_write_factory={can_write_factory} plain={plain} backupReady={backupReady} onFipChange={onFipChange} onEnvironment={onEnvironment} />
            <RecoveryStep network={network} selected={selectedFip} />
          </>}
        </main>
      </div>
    </>
  );
}

const root = document.getElementById('app');
if (!root) throw new Error('Missing application root');
render(<App {...readDeviceData()} />, root);

import { render } from 'preact';
import { useEffect, useState } from 'preact/hooks';
import { Icon, Step } from './components';
import { readDeviceData, type DeviceData, type Partition } from './device';
import { FlashStep } from './flash';
import { ThemePicker } from './theme';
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

function Download({ href, title, description, label }: {
  href: string;
  title: string;
  description: string;
  label: string;
}) {
  return (
    <div class="download">
      <strong>{title}</strong>
      <p>{description}</p>
      <a class="button" href={href}><Icon name="download" />{label}</a>
    </div>
  );
}

function BackupStep({ partitions }: { partitions: Partition[] }) {
  return (
    <Step id="backup" number="01" title="下载原厂备份">
      <div class="downloads">
        <Download href="/backup.tar" title="原厂分区备份"
          description={`全部 ${partitions.length} 个 MTD 分区，包含本机出厂数据和配置。`} label="下载备份（TAR）" />
        <Download href="/factory.bin" title="本机校准数据"
          description="刷引导前保存本机的 MAC 和校准数据（512 KiB）。" label="下载 factory.bin" />
      </div>
      <details class="partition-list">
        <summary>单独下载各分区 <Icon name="chevron" /></summary>
        <div class="table-wrap">
          <table>
            <thead><tr><th scope="col">MTD</th><th scope="col">分区</th><th scope="col">字节数</th><th scope="col">操作</th></tr></thead>
            <tbody>{partitions.map(({ index, name, size }) => (
              <tr key={index}><td>mtd{index}</td><td>{name}</td><td>{size}</td><td><a href={`/backup/${index}`}>下载</a></td></tr>
            ))}</tbody>
          </table>
        </div>
      </details>
    </Step>
  );
}

function RecoveryStep() {
  return (
    <Step id="recovery" number="03" title="进入 U-Boot Web 恢复">
      <ol class="handoff">
        <li>直连设备千兆网口，将电脑网卡设为 <code>192.168.1.2/24</code>，再访问 <a href="http://192.168.1.1/">192.168.1.1</a>。</li>
        <li>如果「UBI 管理 → 写入卷」里有 <strong>factory</strong>，选中它并上传本机 <code>factory.bin</code>，偏移和总大小留空。等写入成功后再上传 HL202-DU-C UBI 版 <code>squashfs-sysupgrade.itb</code>。若 UBI 无法挂接，改用 RAM 安装器初始化，并在 RAM 阶段写入同一个 <code>factory.bin</code>。</li>
        <li>正式 OpenWrt 启动后，电脑网卡切回 <code>192.168.2.2/24</code>，访问 <a href="http://192.168.2.1/">192.168.2.1</a>。</li>
      </ol>
    </Step>
  );
}

function App({ partitions, mode, limits }: DeviceData) {
  return (
    <>
      <header class="bar">
        <div class="bar-inner">
          <span class="identity"><Icon name="device" />en7523-stock2ubi</span>
          <ThemePicker />
        </div>
      </header>
      <div class="layout">
        <StepNav />
        <main>
          <div class="intro">
            <h1>HL202-DU-C 原厂 → OpenWrt</h1>
            <p>先备份本机数据，再刷入 U-Boot，并在恢复网页中完成安装。</p>
          </div>
          <BackupStep partitions={partitions} />
          <FlashStep mode={mode} limits={limits} />
          <RecoveryStep />
        </main>
      </div>
    </>
  );
}

const root = document.getElementById('app');
if (!root) throw new Error('Missing application root');
render(<App {...readDeviceData()} />, root);

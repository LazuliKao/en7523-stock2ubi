export interface Partition {
  index: number;
  name: string;
  size: number;
}

export interface DeviceData {
  profile: 'hl202_du_c' | null;
  mode: string;
  partitions: Partition[];
  can_write_factory: boolean;
  limits: { bl: number; fip: number } | null;
}

const previewData: DeviceData = {
  profile: 'hl202_du_c',
  mode: '前端预览模式，不能刷写设备。请打开设备上运行的工具页面。',
  partitions: [{ index: 0, name: 'bootloader', size: 0x80000 }, { index: 3, name: 'romfile', size: 0x40000 }],
  can_write_factory: true,
  limits: null,
};

export function readDeviceData(): DeviceData {
  const json = document.getElementById('device-data')?.textContent;
  const data = json ? JSON.parse(json) as DeviceData | null : null;
  return data ?? previewData;
}

export interface Partition {
  index: number;
  name: string;
  size: number;
}

export interface DeviceData {
  mode: string;
  partitions: Partition[];
  limits: { bl: number; fip: number } | null;
}

const previewData: DeviceData = {
  mode: '前端预览模式，不能刷写设备。请打开设备上运行的工具页面。',
  partitions: [{ index: 0, name: 'bootloader', size: 0x80000 }, { index: 3, name: 'romfile', size: 0x40000 }],
  limits: null,
};

export function readDeviceData(): DeviceData {
  const json = document.getElementById('device-data')?.textContent;
  const data = json ? JSON.parse(json) as DeviceData | null : null;
  return data ?? previewData;
}

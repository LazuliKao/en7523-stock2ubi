export type RecoveryNetwork = { ipaddr: string; netmask: string; serverip?: string };

function ipv4(value: string | undefined): number | undefined {
  if (!value || !/^(0|[1-9]\d{0,2})(\.(0|[1-9]\d{0,2})){3}$/.test(value)) return;
  const parts = value.split('.').map(Number);
  if (parts.some(part => part > 255)) return;
  return parts.reduce((number, part) => (number * 256 + part) >>> 0, 0);
}

export function recoveryNetwork(entries: string[]): RecoveryNetwork | undefined {
  const values = new Map(entries.map(entry => {
    const separator = entry.indexOf('=');
    return [entry.slice(0, separator), entry.slice(separator + 1)];
  }));
  const ipaddr = values.get('ipaddr'), netmask = values.get('netmask'), serverip = values.get('serverip');
  const ip = ipv4(ipaddr), mask = ipv4(netmask), server = ipv4(serverip);
  if (ip === undefined || mask === undefined || !ipaddr || !netmask) return;
  const hostMask = (~mask) >>> 0;
  if (hostMask < 3 || ((hostMask & (hostMask + 1)) >>> 0) !== 0) return;
  const network = (ip & mask) >>> 0;
  const host = (ip & hostMask) >>> 0;
  if (host === 0 || host === hostMask) return;
  const serverHost = server === undefined ? 0 : (server & hostMask) >>> 0;
  const usableServer = server !== undefined && ((server & mask) >>> 0) === network && server !== ip && serverHost !== 0 && serverHost !== hostMask;
  return { ipaddr, netmask, serverip: usableServer ? serverip : undefined };
}

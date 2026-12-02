declare module 'lzma/src/lzma-d.js' {
  export const LZMA: {
    decompress(input: Uint8Array, done: (output: number[] | string | null, error?: unknown) => void): void;
  };
}

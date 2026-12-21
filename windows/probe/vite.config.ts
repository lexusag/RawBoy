import { resolve } from 'node:path';

const repo = resolve(__dirname, '../..');
const webDir = resolve(repo, 'web');

const isolation = {
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Embedder-Policy': 'require-corp',
};

function isolationHeaders() {
  const middleware = (_req: unknown, res: { setHeader(k: string, v: string): void }, next: () => void) => {
    for (const [k, v] of Object.entries(isolation)) res.setHeader(k, v);
    next();
  };
  return {
    name: 'rawboy-probe-isolation-headers',
    configureServer: (server: { middlewares: { use(fn: typeof middleware): void } }) => void server.middlewares.use(middleware),
    configurePreviewServer: (server: { middlewares: { use(fn: typeof middleware): void } }) => void server.middlewares.use(middleware),
  };
}

export default {
  root: __dirname,
  base: './',
  publicDir: resolve(webDir, 'public'),
  resolve: {
    alias: {
      'onnxruntime-web/jspi': resolve(webDir, 'node_modules/onnxruntime-web/dist/ort.jspi.bundle.min.mjs'),
      'onnxruntime-web/webgpu': resolve(webDir, 'node_modules/onnxruntime-web/dist/ort.webgpu.bundle.min.mjs'),
      'onnxruntime-web/wasm': resolve(webDir, 'node_modules/onnxruntime-web/dist/ort.wasm.bundle.min.mjs'),
    },
  },
  plugins: [isolationHeaders()],
  server: {
    port: 5174,
    strictPort: true,
    fs: { allow: [repo] },
  },
  preview: {
    port: 5174,
    strictPort: true,
  },
  build: {
    outDir: resolve(__dirname, 'dist'),
    emptyOutDir: true,
  },
  worker: { format: 'es' },
  optimizeDeps: { exclude: ['onnxruntime-web'] },
};

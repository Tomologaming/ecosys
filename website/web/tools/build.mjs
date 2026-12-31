// Bundles src/ecosys-noise.js with the pinned @noble dependencies into one
// classic browser script (website/web/ecosys-noise.js) so the static page has
// no runtime network dependency. Run `npm install && npm run build` here.
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const outfile = resolve(here, '..', 'ecosys-noise.js');

const banner = `/*
 * ecosys /web browser Noise session - generated bundle, do not edit directly.
 * Source: website/web/tools/src/ecosys-noise.js
 * Rebuild: cd website/web/tools && npm install && npm run build
 * Bundles @noble/curves 2.5.2, @noble/ciphers 2.5.0, @noble/hashes 2.5.1 (MIT).
 */`;

await build({
  entryPoints: [resolve(here, 'src', 'ecosys-noise.js')],
  outfile,
  bundle: true,
  format: 'iife',
  globalName: 'EcosysNoise',
  target: ['es2020'],
  legalComments: 'none',
  banner: { js: banner },
  minify: true,
  sourcemap: false,
});
console.log(`built ${outfile}`);

'use strict';
// Run only in a fresh, disposable git archive of GSM-agent, never in a checkout.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { generateKeyPairSync, hash } = require('node:crypto');
const { execFileSync } = require('node:child_process');
const { checkCatalog, adapt } = require('./release.cjs');
const root = process.cwd();
const run = (file, args, env = process.env, cwd = root) => execFileSync(file, args, { stdio: 'inherit', cwd, env });
assert(!fs.existsSync('.git') && fs.existsSync('tools/dev-run/src/main.rs'));
assert(!fs.existsSync('test-input'));
fs.mkdirSync('test-input', { mode: 0o700 });
adapt(root);
run('cargo', ['build', '--offline', '--locked', '-p', 'gsm-dev-run']);
const exe = process.platform === 'win32' ? '.exe' : '';
const tool = path.resolve('target/debug/gsm-dev-run' + exe);
const plugins = JSON.parse(fs.readFileSync('plugins/build-manifest.json')).plugins;
const keys = generateKeyPairSync('ed25519');
const key = path.resolve('test-input/ephemeral.pk8');
const publicHex = keys.publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('hex');
const env = { ...process.env, GSM_RELEASE_PUBLIC_KEY_HEX: publicHex, GSM_RELEASE_SIGNING_KEY: key };
fs.writeFileSync(key, keys.privateKey.export({ format: 'der', type: 'pkcs8' }), { mode: 0o600 });
try {
    for (const os of ['linux', 'windows']) {
        const id = 'demo.echo';
        const file = 'gsm-demo-echo' + (os === 'windows' ? '.exe' : '');
        fs.writeFileSync('test-input/' + file, os, { flag: 'wx' });
        const stage = path.resolve('test-input', os);
        run(tool, ['--hpc-selection', os, stage, path.resolve('test-input'), id]);
        const m = JSON.parse(fs.readFileSync(path.join(stage, 'release-manifest.json')));
        assert.equal(m.os, os);
        checkCatalog(m, plugins.filter(p => p.id === id), 'plugins');
        assert.throws(() => checkCatalog(m, plugins, 'plugins'));
        const ext = os === 'linux' ? '.tar.gz' : '.zip';
        const raw = stage + ext;
        const entries = ['release-manifest.json', ...m.files.map(f => f.path), ...m.components.flatMap(c => c.files.map(f => f.path))];
        if (os === 'linux') run('tar', ['-czf', raw, ...entries], process.env, stage);
        else if (process.platform !== 'win32') run('zip', ['-qX0', raw, ...entries], process.env, stage);
        else run('pwsh', ['-NoProfile', '-Command', [
            '$ErrorActionPreference="Stop"',
            '$z=[IO.Compression.ZipFile]::Open($env:RAW_ZIP,"Create")',
            'try { foreach($f in ($env:FILES | ConvertFrom-Json)) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z,(Resolve-Path $f).Path,$f,"NoCompression") } } finally { $z.Dispose() }'
        ].join(';')], { ...process.env, RAW_ZIP: raw, FILES: JSON.stringify(entries) }, stage);
        run(tool, ['--sign-package', raw, stage + '-signed' + ext, hash('sha256', fs.readFileSync(raw), 'hex')], env);
    }
    for (const mode of ['agent', 'panel']) {
        const m = { formatVersion: mode === 'agent' ? 1 : 3, os: 'linux', arch: 'x86_64', components: [{ id: 'gsm-' + mode }] };
        checkCatalog(m, [], mode);
        assert.throws(() => checkCatalog(m, [], 'full'));
    }
} finally {
    fs.unlinkSync(key);
}

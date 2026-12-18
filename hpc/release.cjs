'use strict';
// Cross-target adapter for package-assets.ps1 and bundle-distribution.ps1.
// No private key bytes enter Node. The project's signer reopens each archive.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { hash } = require('node:crypto');
const { execFileSync } = require('node:child_process');
const root = process.cwd();
const read = p => JSON.parse(fs.readFileSync(p));
const sha = p => hash('sha256', fs.readFileSync(p), 'hex');
const run = (cmd, args, cwd = root, env = process.env) =>
    execFileSync(cmd, args, { cwd, env, stdio: 'inherit' });
const supported = (plugins, os) => plugins.filter(p => !p.supportedTargets?.length ||
    p.supportedTargets.some(t => t.os === os && t.arch === 'x86_64'));
const manifest = 'release-manifest.json';
const safe = p => {
    assert.match(p, /^[A-Za-z0-9_][A-Za-z0-9_.+/-]*$/);
    assert(!p.split('/').some(v => !v || v === '..' || v === '.'));
    return p;
};
function copy(src, dst) {
    assert(fs.lstatSync(src).isFile());
    fs.mkdirSync(path.dirname(dst), { recursive: true });
    fs.copyFileSync(src, dst, fs.constants.COPYFILE_EXCL);
}
function write(file, text) {
    fs.writeFileSync(file, text, { flag: 'wx' });
}
function sums(dir, names) {
    return names.slice().sort().map(n => `${sha(path.join(dir, n))}  ${n}\n`).join('');
}
function checkCatalog(m, plugins) {
    const labels = a => a.map(p => `${p.id}@${p.version}`).sort();
    assert.equal(m.formatVersion, 3);
    assert.equal(m.arch, 'x86_64');
    assert.deepEqual(labels(m.components.filter(c => c.kind === 'plugin')), labels(supported(plugins, m.os)));
    for (const id of ['gsm-panel', 'gsm-agent', 'gsm-dev-client'])
        assert.equal(m.components.filter(c => c.id === id).length, 1);
}

// Share the same revision's descriptor, notices, versions and schema. Recompute
// every Windows-specific manifest and digest in the canonical Rust field order.
function windows(linux, plugins, input, bin, out) {
    const m = structuredClone(linux);
    m.os = 'windows';
    const catalog = new Map(supported(plugins, m.os).map(p => [p.id, p]));
    m.components = m.components.filter(c => c.kind !== 'fileExecutor' && (c.kind !== 'plugin' || catalog.has(c.id)));
    for (const f of m.files) copy(path.join(input, safe(f.path)), path.join(out, f.path));
    for (const c of m.components) {
        const p = catalog.get(c.id);
        const entry = p ? safe(p.binary) + '.exe' : safe(c.id) + '.exe';
        if (!p) c.path = 'bin/' + entry;
        const rel = p ? safe(c.path) + '/' + entry : c.path;
        const dest = path.join(out, rel);
        copy(path.join(bin, entry), dest);
        const digest = sha(dest);
        c.files = [{ path: rel, sha256: digest }];
        if (!p) continue;
        const pm = c.pluginManifest;
        pm.os = m.os;
        pm.entry = entry;
        if (p.id === 'file.manager') pm.defaultEnabled = true;
        const deps = [...(p.dependencies || []), ...(p.platformDependencies?.windows || [])];
        if (!deps.length) delete pm.dependencies;
        else {
            const { agentVersionRequirement, ...fields } = pm;
            c.pluginManifest = { ...fields, dependencies: deps, agentVersionRequirement };
        }
        c.packageDigest = hash('sha256', JSON.stringify(c.pluginManifest) + digest, 'hex');
        const meta = c.path + '/plugin.json';
        write(path.join(out, meta), JSON.stringify(c.pluginManifest, null, 2) + '\n');
        c.files.push({ path: meta, sha256: sha(path.join(out, meta)) });
    }
    checkCatalog(m, plugins);
    write(path.join(out, manifest), JSON.stringify(m, null, 2) + '\n');
    return m;
}

function publish(key) {
    const catalog = read('GSM-agent/plugins/build-manifest.json').plugins;
    const releases = fs.readdirSync('native/releases').filter(n => n.startsWith('release-'));
    assert.equal(releases.length, 1);
    const native = path.resolve('native/releases', releases[0]);
    const payload = path.join(native, 'payload');
    const linux = read(path.join(payload, manifest));
    assert.equal(linux.os, 'linux');
    checkCatalog(linux, catalog);
    const win = windows(linux, catalog, payload, 'win', 'windows');
    const tool = process.env.GSM_TOOL;
    const sign = (src, dest) => run(tool, ['--sign-package', src, dest, sha(src)], root,
        { ...process.env, GSM_RELEASE_SIGNING_KEY: key });
    const license = 'LICENSE-GSM-agent.txt';
    const source = 'SOURCE.txt';
    copy('GSM-agent/LICENSE', 'dist/' + license);
    write('dist/' + source, `Build sources (repository access required):\nhttps://github.com/GSManagerXZ/GSM-agent/tree/${process.env.AGENT_REV}\nhttps://github.com/GSManagerXZ/GSM-panel/tree/${process.env.PANEL_REV}\nSource archives are not included.\n`);
    const assets = [license, source];
    for (const m of [linux, win]) {
        const isLinux = m === linux;
        const suffix = `${m.os}-x86_64`;
        const ext = isLinux ? 'tar.gz' : 'zip';
        const name = `gsmanager-${suffix}.${ext}`;
        const stage = path.resolve('suite-' + m.os);
        const base = isLinux ? payload : path.resolve('windows');
        fs.mkdirSync(stage);
        const pluginDir = `plugins/${suffix}`;
        fs.mkdirSync(`dist/${pluginDir}`, { recursive: true });
        const paths = obj => [...obj.files, ...obj.components.flatMap(c => c.files)].map(f => safe(f.path));
        const inner = path.join(stage, name);
        if (isLinux) sign(path.join(native, name), inner);
        else {
            const raw = path.resolve('windows-unsigned.zip');
            run('zip', ['-qX0', raw, manifest, ...paths(m)], base);
            sign(raw, inner);
        }
        let combo;
        for (const p of m.components.filter(c => c.kind === 'plugin')) {
            const file = `gsm-plugin-${safe(p.id)}-${safe(p.version).replaceAll('+', '-')}-${suffix}.${ext}`;
            assert(!file.includes('/'));
            const asset = `${pluginDir}/${file}`;
            const components = [p];
            if (isLinux && p.id === 'file.manager') {
                const executor = m.components.find(c => c.kind === 'fileExecutor' && c.id === 'gsm-file-executor');
                assert(executor);
                components.push(executor);
                combo = `dist/${asset}`;
            }
            const files = m.files.filter(f => f.path === 'README.md' || f.path.startsWith(`docs/${p.id}-`));
            const split = { formatVersion: 2, os: m.os, arch: m.arch, components, files };
            const dir = path.resolve('split-' + file);
            fs.mkdirSync(dir);
            write(path.join(dir, manifest), JSON.stringify(split) + '\n');
            for (const f of paths(split)) copy(path.join(base, f), path.join(dir, f));
            const raw = path.resolve('raw-' + file);
            if (isLinux) run('tar', ['--format=ustar', '-czf', raw, manifest, ...paths(split)], dir);
            else run('zip', ['-qX0', raw, manifest, ...paths(split)], dir);
            sign(raw, `dist/${asset}`);
            assets.push(asset);
        }
        const setup = isLinux ? 'gsm-setup.sh' : 'gsm-setup.exe';
        const entries = [name, setup, license, 'LICENSE-GSM-panel.txt', source];
        copy('dist/' + license, path.join(stage, license));
        copy('dist/' + source, path.join(stage, source));
        copy('GSM-panel/LICENSE', path.join(stage, 'LICENSE-GSM-panel.txt'));
        if (isLinux) {
            assert(combo);
            const embedded = 'web-upgrade/file-components-linux-x86_64.tar.gz';
            copy(combo, path.join(stage, embedded));
            entries.push(embedded);
            run(tool, ['--workspace', path.resolve('GSM-agent'), '--linux-setup-only', stage], root,
                { ...process.env, GSM_TRUSTED_FILE_BUNDLE_SHA256: sha(combo) });
        } else copy('win/' + setup, path.join(stage, setup));
        const list = `SHA256SUMS-${suffix}.txt`;
        write(path.join(stage, list), sums(stage, entries));
        const suiteName = `gsmanager-${suffix}.zip`;
        const suite = path.resolve('dist', suiteName);
        run('zip', ['-qX0', suite, ...entries, list], stage);
        run('unzip', ['-tq', suite]);
        assets.push(suiteName);
    }
    write('dist/SHA256SUMS.txt', sums('dist', assets));
}

if (require.main === module) {
    if (process.argv[2] === 'packages') {
        const items = supported(read('plugins/build-manifest.json').plugins, 'windows');
        assert.deepEqual(items.filter(p => p.goModule).map(p => p.goModule), ['network-egress']);
        console.log(items.filter(p => p.package).map(p => safe(p.package)).join(' '));
    } else {
        assert.equal(process.argv[2], 'publish');
        publish(process.argv[3]);
    }
}
module.exports = { windows };

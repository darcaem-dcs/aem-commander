// Downloads a public GitHub repository and installs it as a module
const fs = require('fs');
const os = require('os');
const path = require('path');
const AdmZip = require('adm-zip');
const { installModule } = require('./moduleLoader.js');

const MAX_BYTES = 50 * 1024 * 1024;

// https://github.com/<owner>/<repo>  or  .../tree/<branch or tag>
function zipUrl(url) {
    const m = /^https:\/\/github\.com\/([\w.-]+)\/([\w.-]+?)(?:\.git)?(?:\/tree\/([\w./-]+?))?\/?$/.exec(String(url).trim());
    if (!m) throw new Error('not a GitHub repository address');
    return `https://codeload.github.com/${m[1]}/${m[2]}/zip/${m[3] || 'HEAD'}`;
}

async function installFromGitHub(url, userRoot) {
    const res = await fetch(zipUrl(url), { signal: AbortSignal.timeout(60000) });
    if (!res.ok) throw new Error(`download failed (HTTP ${res.status}): check the address, and that the repository is public`);
    const data = Buffer.from(await res.arrayBuffer());
    if (data.length > MAX_BYTES) throw new Error('the download is larger than 50 MB');
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aem-mod-'));
    try {
        new AdmZip(data).extractAllTo(tmp, true);
        const root = path.join(tmp, fs.readdirSync(tmp)[0]);    // GitHub wraps everything in one folder
        if (!fs.existsSync(path.join(root, 'module.json'))) throw new Error('no module.json in that branch');
        return installModule(root, userRoot);
    } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
    }
}

module.exports = { installFromGitHub, zipUrl };

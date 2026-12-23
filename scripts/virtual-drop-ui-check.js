const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

if (!process.versions.electron) {
    const env = { ...process.env };
    delete env.ELECTRON_RUN_AS_NODE;
    const result = spawnSync(require('electron'), [__filename], { env, stdio: 'inherit', timeout: 60000 });
    if (result.error) console.error(result.error);
    process.exit(result.status == null ? 1 : result.status);
}

const { app, BrowserWindow } = require('electron');
const root = path.resolve(__dirname, '..');
const temporaryRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-virtual-drop-check-'));
const bundle = path.join(temporaryRoot, 'test.kangaroo');
fs.mkdirSync(bundle);
fs.writeFileSync(path.join(bundle, 'text.md'), '# Test\n');
const externalFile = path.join(temporaryRoot, 'explorer.txt');
fs.writeFileSync(externalFile, 'Explorer file');
app.setPath('userData', path.join(temporaryRoot, 'profile'));
BrowserWindow.prototype.show = () => {};
BrowserWindow.prototype.focus = () => {};

app.whenReady().then(async () => {
    try {
        const ready = new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('Application did not load')), 15000);
            app.once('browser-window-created', (_, window) => {
                const loadFile = window.loadFile.bind(window);
                window.loadFile = () => loadFile(path.join(root, 'index.html'));
                window.webContents.once('did-finish-load', () => {
                    clearTimeout(timer);
                    resolve(window);
                });
            });
        });
        require('../main');
        const window = await ready;
        const message = await window.webContents.executeJavaScript(`(async () => {
            const assert = nodeRequire('assert/strict');
            const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
            window.alert = message => { throw new Error('Unexpected alert: ' + message); };
            await waitForEditorReady();
            assert.ok(await openBundleFromExternalPath(${JSON.stringify(bundle)}, { skipConfirm: true }));
            const root = window.editor.getRootElement();
            const rect = root.getBoundingClientRect();
            const x = rect.left + Math.min(rect.width / 2, 100);
            const y = rect.top + Math.min(rect.height / 2, 35);
            const transfer = new DataTransfer();
            transfer.items.add(new File(['微信附件内容'], '微信资料.txt', { type: 'text/plain' }));
            transfer.items.add(new File(['PDF TEST'], '测试.pdf', { type: 'application/pdf' }));
            const imageBytes = fs.readFileSync(path.join(__dirname, 'build', 'icon.png'));
            transfer.items.add(new File([Uint8Array.from(imageBytes)], '图片.png', { type: 'image/png' }));
            assert.equal(getDroppedFilePath(transfer.files[0]), '');
            for (const type of ['dragenter', 'dragover', 'drop']) {
                root.dispatchEvent(new DragEvent(type, {
                    bubbles: true, cancelable: true, clientX: x, clientY: y, dataTransfer: transfer
                }));
            }
            const attachmentDir = path.join(window.currentPath, 'attachments');
            for (let attempt = 0; attempt < 200; attempt++) {
                if (fs.existsSync(path.join(attachmentDir, '测试.pdf')) &&
                    fs.existsSync(path.join(attachmentDir, '微信资料.txt'))) break;
                await wait(25);
            }
            assert.equal(fs.readFileSync(path.join(attachmentDir, '微信资料.txt'), 'utf8'), '微信附件内容');
            assert.equal(fs.readFileSync(path.join(attachmentDir, '测试.pdf'), 'utf8'), 'PDF TEST');
            const documentJson = JSON.stringify(window.editor.editor.getJSON());
            assert.ok(documentJson.includes('微信资料.txt'), documentJson);
            assert.ok(documentJson.includes('测试.pdf'), documentJson);
            for (let attempt = 0; attempt < 200 && !JSON.stringify(window.editor.editor.getJSON()).includes('"type":"image"'); attempt++) await wait(25);
            assert.ok(JSON.stringify(window.editor.editor.getJSON()).includes('"type":"image"'), 'Dropped image must be inserted');
            const explorerPath = ${JSON.stringify(externalFile)};
            const explorerTransfer = {
                types: ['Files'], items: [],
                files: [{ name: 'explorer.txt', path: explorerPath, type: 'text/plain' }],
                dropEffect: 'copy', getData: () => ''
            };
            for (const type of ['dragenter', 'dragover', 'drop']) {
                const event = new DragEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y });
                Object.defineProperty(event, 'dataTransfer', { value: explorerTransfer });
                root.dispatchEvent(event);
            }
            const explorerTarget = path.join(attachmentDir, 'explorer.txt');
            for (let attempt = 0; attempt < 200 && !fs.existsSync(explorerTarget); attempt++) await wait(25);
            assert.equal(fs.readFileSync(explorerTarget, 'utf8'), 'Explorer file');
            const itemFile = new File(['item data'], 'item.txt', { type: 'text/plain' });
            const itemTransfer = {
                types: [], files: [], dropEffect: 'copy', getData: () => '',
                items: [{ kind: 'file', getAsFile: () => itemFile }]
            };
            for (const type of ['dragenter', 'dragover', 'drop']) {
                const event = new DragEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y });
                Object.defineProperty(event, 'dataTransfer', { value: itemTransfer });
                root.dispatchEvent(event);
            }
            const itemTarget = path.join(attachmentDir, 'item.txt');
            for (let attempt = 0; attempt < 200 && !fs.existsSync(itemTarget); attempt++) await wait(25);
            assert.equal(fs.readFileSync(itemTarget, 'utf8'), 'item data');
            return 'Virtual file drag check passed.';
        })()`);
        console.log(message);
        app.exit(0);
    } catch (error) {
        console.error(error);
        app.exit(1);
    }
});

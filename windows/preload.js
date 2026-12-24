const { contextBridge, ipcRenderer, webUtils } = require('electron');

const calls = ['ingest', 'add-bytes', 'image-size', 'drop-blob', 'clear', 'read-board', 'write-board', 'labels', 'export-pdf', 'pick-open', 'pick-save',
  'pick-pdf', 'ask-save', 'error', 'title', 'copy-png', 'startup-paths', 'window'];
contextBridge.exposeInMainWorld('host', {
  ...Object.fromEntries(calls.map(c => [c.replace(/-(.)/g, (_, l) => l.toUpperCase()), (...a) => ipcRenderer.invoke(c, ...a)])),
  pathOf: file => webUtils.getPathForFile(file),
  on: (channel, f) => { if (['command', 'toast', 'open-paths'].includes(channel)) ipcRenderer.on(channel, (_, ...a) => f(...a)); },
});

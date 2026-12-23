'use strict';

// The TLS listener of a phone address, for the reader (server.js) and, on a node, the organizer (herdr-organizer/phone.js): the certificate `tailscale cert`
// wrote, checked before it is served, and picked up again when it is renewed.

const crypto = require('crypto');
const fs = require('fs');
const https = require('https');
const net = require('net');
const tls = require('tls');

const RECHECK_MS = 60 * 60 * 1000;  // how often a running listener looks for a renewed certificate

// The TLS certificate and key files, or { error } saying in one plain sentence what is wrong. stamp changes when
// either file does, so a renewed certificate is noticed.
function readCertificate({ host, certFile, keyFile }) {
  // A Tailscale name has dots (<machine>.<tailnet>.ts.net); "localhost" is also taken, for a scratch certificate in a test.
  if (typeof host !== 'string' || net.isIP(host) || /^[\d.]+$/.test(host) || (host !== 'localhost' && !/^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/i.test(host))) return { error: 'the machine has no Tailscale name to serve HTTPS under' };
  let cert;
  let key;
  let stamp;
  try {
    cert = fs.readFileSync(certFile);
    key = fs.readFileSync(keyFile);
    stamp = [certFile, keyFile].map((file) => fs.statSync(file).mtimeMs).join(':');
  } catch { return { error: `the Tailscale certificate is not there (${certFile}); turn on HTTPS certificates for the tailnet, then run serve.sh cert` }; }
  let parsed;
  try {
    parsed = new crypto.X509Certificate(cert);
    tls.createSecureContext({ cert, key });
  } catch { return { error: 'the Tailscale certificate or its key cannot be read' }; }
  if (!parsed.checkHost(host)) return { error: `the Tailscale certificate is not for ${host}` };
  if (Date.parse(parsed.validTo) <= Date.now()) return { error: 'the Tailscale certificate has expired; run serve.sh cert to renew it' };
  return { cert, key, stamp, expires: Date.parse(parsed.validTo) / 1000 };
}

// Binds ip at files.port with the certificate `first` (readCertificate(files), already done). files is { host, port, certFile, keyFile[, recheckMs] }.
// Resolves to { info: { host, port, expires }, close } or, when the address cannot be bound, { error }.
function listenTls({ ip, files, first, handler }) {
  return new Promise((resolve) => {
    let current = first;
    const server = https.createServer({ cert: current.cert, key: current.key, minVersion: 'TLSv1.2' }, handler);
    // A renewed certificate (tailscale cert again, or serve.sh cert) is picked up without a restart.
    const watch = setInterval(() => {
      const fresh = readCertificate(files);
      if (!fresh.error && fresh.stamp !== current.stamp) { current = fresh; server.setSecureContext({ cert: fresh.cert, key: fresh.key }); }
    }, files.recheckMs || RECHECK_MS);
    watch.unref();
    server.on('error', (error) => {
      if (server.listening) { process.stderr.write(`Tailnet HTTPS listener error: ${error.code || error.message}\n`); return; }
      clearInterval(watch);
      resolve({ error: `${ip}:${files.port} could not be bound (${error.code || error.message})` });
    });
    server.listen(files.port, ip, () => resolve({
      info: { host: files.host.toLowerCase(), port: server.address().port, expires: current.expires },
      close: () => { clearInterval(watch); server.close(); },
    }));
  });
}

module.exports = { readCertificate, listenTls };

'use strict';

// The browser's script policy for the organizer page (S4 of the multi-machine plan).
//
// The page draws text that another machine's organizer sent (workspace and tab names, folders, reports), and it holds this machine's token: a script that ran in it
// could arm a rollover or save an identity here. boundary.js refuses what a machine may not say, and the page escapes every value it draws; this is the third layer,
// for the day one escape is missed. The page is one file with one inline script and no inline event handlers, so the policy can name that script by its hash: the
// browser then runs that script and no other (not one a value injected into the page, not a handler attribute, not a `javascript:` link), and loads no plugin.
// Styles, fonts and requests to the page's own address are left as they are.
//
// A page that is not that page (more than one script, a script with attributes) gets the older policy, never one that would stop it from running: a test fails
// instead, so the change is seen when it is made.

const crypto = require('crypto');

const BASE = "frame-ancestors 'none'; base-uri 'none'";

function inlineScripts(html) {
  const found = [];
  const pattern = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let match;
  while ((match = pattern.exec(html))) found.push({ attributes: match[1].trim(), text: match[2] });
  return found;
}

// The Content-Security-Policy value for this page text (a string or a Buffer).
function contentSecurityPolicy(page) {
  const scripts = inlineScripts(Buffer.isBuffer(page) ? page.toString('utf8') : String(page));
  if (scripts.length !== 1 || scripts[0].attributes !== '') return BASE;
  const hash = crypto.createHash('sha256').update(scripts[0].text, 'utf8').digest('base64');
  return `${BASE}; object-src 'none'; script-src 'sha256-${hash}'`;
}

// The response headers for the organizer page, the same everywhere it is served.
function pageHeaders(page) {
  return {
    'Content-Type': 'text/html; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'X-Frame-Options': 'DENY',
    'Content-Security-Policy': contentSecurityPolicy(page),
  };
}

module.exports = { contentSecurityPolicy, pageHeaders, inlineScripts, BASE };

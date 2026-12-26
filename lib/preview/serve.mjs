#!/usr/bin/env node
// serve.mjs -- the one small server behind bin/preview. It listens on 127.0.0.1 only and serves every
// branch from one port: /_p/<name> remembers the name in a cookie and goes to ?to=/page (default /).
// Usage: serve.mjs run|start <root> <port> | id <root> | page </page>
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, realpathSync } from "node:fs";
import { readFile, realpath, stat } from "node:fs/promises";
import { createServer } from "node:http";
import { extname, join, sep } from "node:path";
import { fileURLToPath } from "node:url";

const TYPES = {
  ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css",
  ".json": "application/json", ".map": "application/json", ".txt": "text/plain; charset=utf-8", ".xml": "application/xml",
  ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif",
  ".webp": "image/webp", ".avif": "image/avif", ".ico": "image/x-icon", ".woff": "font/woff", ".woff2": "font/woff2",
  ".ttf": "font/ttf", ".wasm": "application/wasm", ".pdf": "application/pdf", ".mp4": "video/mp4",
  ".webmanifest": "application/manifest+json",
};
// One slash, then printable ASCII without a backslash: "//host", "/\host" and "/<tab>/host" all leave the site.
const PAGE = /^\/(?!\/)[!-[\]-~]*$/;

// A foreign website can point its own name at 127.0.0.1. So a preview answers to these names and the host of its base.
const LOCAL = ["127.0.0.1", "localhost"];

const [mode, arg, portText] = process.argv.slice(2);
const self = fileURLToPath(import.meta.url);
const hash = (...parts) => createHash("sha256").update(parts.join("\0")).digest("hex").slice(0, 16);
// Which folder and which version of this file a server runs. The command replaces a server with an old id.
const ids = (root) => [hash(root), hash(readFileSync(self))];

if (mode === "page") process.exit(PAGE.test(arg ?? "") ? 0 : 1);
else if (mode === "id") console.log(ids(realpathSync(arg)).join(" "));
else if (mode === "start") spawn(process.execPath, [self, "run", arg, portText], { detached: true, stdio: "ignore", env: {} }).unref();
else if (mode === "run") run(realpathSync(arg), Number(portText));
else process.exit(64);

function run(root, port) {
  const [rootId, codeId] = ids(root);

  // The folder of one preview, resolved once per request, so a swap in the middle never mixes two builds.
  const open = async (name) => {
    const dir = await realpath(join(root, "sites", name));
    const { commit, base } = JSON.parse(await readFile(join(dir, "meta.json"), "utf8"));
    return { dir: join(dir, "site"), commit, hosts: URL.canParse(base) ? [...LOCAL, new URL(base).hostname] : LOCAL };
  };
  // The bytes of a file, or null. A symbolic link that points outside the site counts as missing.
  const read = async (dir, path) => {
    try {
      const file = await realpath(join(dir, path));
      if (!file.startsWith(dir + sep)) return null;
      return (await stat(file)).isFile() ? [extname(file), await readFile(file)] : null;
    } catch { return null; }
  };

  createServer(async (req, res) => {
    const end = (code, body = "", head = {}) =>
      res.writeHead(code, { "cache-control": "no-store", "x-robots-tag": "noindex", "content-type": "text/plain; charset=utf-8", ...head }).end(body);
    try {
      if (req.method !== "GET" && req.method !== "HEAD") return end(405, "read only");
      // All branches share one address, so a service worker of one would answer for the others.
      if (req.headers["service-worker"]) return end(404, "no service workers in a preview");
      const url = new URL(req.url, "http://x");
      const path = decodeURIComponent(url.pathname);
      const host = new URL(`http://${req.headers.host}`).hostname;
      if (path === "/_p/" && LOCAL.includes(host)) return end(200, `${rootId} ${codeId} ${process.pid}\n`);
      const pick = /^\/_p\/([a-z0-9-]+)(\/commit)?$/.exec(path);
      if (pick) {
        const { commit, hosts } = await open(pick[1]);
        if (!hosts.includes(host)) return end(403, "unknown host");
        if (pick[2]) return end(200, `${commit}\n`);
        const to = url.searchParams.get("to") ?? "/";
        if (!PAGE.test(to)) return end(400, "the page must be a path on this site, like /settings");
        return end(302, "", { "set-cookie": `preview=${pick[1]}; Path=/; HttpOnly; SameSite=Lax`, location: to });
      }
      const name = /(?:^|; )preview=([a-z0-9-]+)(?:;|$)/.exec(req.headers.cookie ?? "")?.[1];
      if (!name) return end(404, "open a link that starts with /_p/");
      // No hidden files and no way up: a part of the path never begins with a dot.
      if (path.split("/").some((part) => part.startsWith("."))) return end(404, "not found");
      const { dir, commit, hosts } = await open(name);
      if (!hosts.includes(host)) return end(403, "unknown host");
      // A page without its own file belongs to the router of the app. Only a browser that asks for a page gets it.
      const tries = extname(path) ? [path] : [path, `${path}/index.html`, `${path}.html`];
      if (!extname(path) && (req.headers.accept ?? "").includes("text/html")) tries.push("/index.html");
      for (const file of tries) {
        const hit = await read(dir, file);
        if (hit) return end(200, hit[1], { "content-type": TYPES[hit[0].toLowerCase()] ?? "application/octet-stream", "x-preview-commit": commit });
      }
      end(404, "not found");
    } catch { end(404, "not found"); }
  }).listen(port, "127.0.0.1");
}

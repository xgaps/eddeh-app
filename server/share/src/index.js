// Eddeh share links. PUT /upload (with the upload key) stores a PNG in R2
// and answers {url, expires}; GET /<id> serves it until it expires. The
// bucket's lifecycle rule deletes objects after KEEP_DAYS as well.

const ALPHABET = "23456789abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ";
const MAX_BYTES = 25 * 1024 * 1024;

function newId(length = 8) {
  const bytes = crypto.getRandomValues(new Uint8Array(length));
  return Array.from(bytes, (b) => ALPHABET[b % ALPHABET.length]).join("");
}

function timingSafeEqual(a, b) {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

function text(body, status) {
  return new Response(body + "\n", { status, headers: { "content-type": "text/plain; charset=utf-8" } });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const keepMs = Number(env.KEEP_DAYS || 7) * 86400 * 1000;

    if (url.pathname === "/upload") {
      if (request.method !== "PUT" && request.method !== "POST") return text("Use PUT", 405);
      const auth = request.headers.get("authorization") || "";
      if (!env.UPLOAD_KEY || !timingSafeEqual(auth, `Bearer ${env.UPLOAD_KEY}`)) return text("Not allowed", 401);
      if ((request.headers.get("content-type") || "") !== "image/png") return text("PNG only", 415);
      const body = await request.arrayBuffer();
      if (body.byteLength === 0) return text("Empty upload", 400);
      if (body.byteLength > MAX_BYTES) return text("Too large", 413);
      const sig = new Uint8Array(body, 0, 8);
      if (sig[0] !== 0x89 || sig[1] !== 0x50 || sig[2] !== 0x4e || sig[3] !== 0x47) return text("PNG only", 415);

      const id = newId();
      const expires = new Date(Date.now() + keepMs);
      await env.SHARES.put(`${id}.png`, body, {
        httpMetadata: { contentType: "image/png" },
        customMetadata: { expires: expires.toISOString() },
      });
      return Response.json({ url: `${url.origin}/${id}`, expires: expires.toISOString() });
    }

    if (request.method !== "GET" && request.method !== "HEAD") return text("Not found", 404);
    if (url.pathname === "/") return Response.redirect("https://eddeh.app", 302);

    const id = url.pathname.slice(1).replace(/\.png$/, "");
    if (!/^[0-9A-Za-z]{6,12}$/.test(id)) return text("Not found", 404);
    const object = await env.SHARES.get(`${id}.png`);
    if (!object) return text("This link has expired or doesn't exist.", 404);
    const expires = Date.parse(object.customMetadata?.expires || "") || object.uploaded.getTime() + keepMs;
    if (Date.now() > expires) return text("This link has expired.", 410);

    const left = Math.max(0, Math.floor((expires - Date.now()) / 1000));
    return new Response(request.method === "HEAD" ? null : object.body, {
      headers: {
        "content-type": "image/png",
        "cache-control": `public, max-age=${Math.min(left, 86400)}`,
        "content-disposition": `inline; filename="eddeh-${id}.png"`,
        "x-robots-tag": "noindex",
        etag: object.httpEtag,
      },
    });
  },
};

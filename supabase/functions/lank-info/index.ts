// Hämtar namn, pris och bild från en produktlänk åt julönskelistan.
// Bara vuxen-/föräldrakod får använda den (kollas mot databasen).
const SUPA = "https://zldqkmixhqeyeqbccwsv.supabase.co";
const KEY = "sb_publishable_KtQJklCpL4bKjJ-6NrdeCQ_Fg35f8hB";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

function privateHost(h: string) {
  h = h.toLowerCase();
  return h === "localhost" || h.endsWith(".local") || h.endsWith(".internal") || h.endsWith(".supabase.co") ||
    /^\d+\.\d+\.\d+\.\d+$/.test(h) || h.includes(":") || !h.includes(".");
}
const ent = (s: string) => s.replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
  .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(+d))
  .replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&nbsp;/g, " ").replace(/&amp;/g, "&");
function meta(html: string, key: string) {
  const re = new RegExp(`<meta[^>]+(?:property|name|itemprop)=["']${key}["'][^>]*>`, "i");
  const tag = html.match(re)?.[0];
  if (!tag) return null;
  const c = tag.match(/content=["']([^"']*)["']/i)?.[1];
  return c ? ent(c).trim() : null;
}
function num(v: unknown): number | null {
  if (v == null) return null;
  if (typeof v === "number") return isFinite(v) ? v : null;
  let s = String(v).replace(/[^\d.,]/g, "");
  if (!s) return null;
  if (/,\d{1,2}$/.test(s)) s = s.replace(/\./g, "").replace(",", ".");
  else s = s.replace(/,/g, "");
  const n = parseFloat(s);
  return isFinite(n) && n > 0 && n < 100000 ? n : null;
}
function findProduct(node: any, depth = 0): any {
  if (!node || depth > 6) return null;
  if (Array.isArray(node)) { for (const x of node) { const r = findProduct(x, depth + 1); if (r) return r; } return null; }
  if (typeof node !== "object") return null;
  const t = node["@type"]; const types = Array.isArray(t) ? t : [t];
  if (types.some((x: string) => /product/i.test(String(x)))) return node;
  for (const k of ["@graph", "mainEntity", "itemListElement", "item"]) { const r = findProduct(node[k], depth + 1); if (r) return r; }
  return null;
}
function imgOf(v: any): string | null {
  if (!v) return null;
  if (typeof v === "string") return v;
  if (Array.isArray(v)) return imgOf(v[0]);
  return v.url || v.contentUrl || null;
}
function extract(html: string, base: string) {
  let title: string | null = null, price: number | null = null, currency: string | null = null, image: string | null = null;
  for (const m of html.matchAll(/<script[^>]+type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi)) {
    try {
      const p = findProduct(JSON.parse(m[1].trim()));
      if (!p) continue;
      title ??= p.name ? ent(String(p.name)) : null;
      image ??= imgOf(p.image);
      const offers = Array.isArray(p.offers) ? p.offers : (p.offers ? [p.offers] : []);
      for (const o of offers) {
        const pr = num(o.price ?? o.lowPrice ?? o.priceSpecification?.price ?? (Array.isArray(o.priceSpecification) ? o.priceSpecification[0]?.price : null));
        if (pr) { price ??= pr; currency ??= o.priceCurrency || o.priceSpecification?.priceCurrency || null; break; }
      }
      if (title) break;
    } catch { /* trasig JSON-LD */ }
  }
  title ??= meta(html, "og:title") || meta(html, "twitter:title");
  if (!title) { const t = html.match(/<title[^>]*>([^<]*)<\/title>/i)?.[1]; title = t ? ent(t).trim() : null; }
  image ??= meta(html, "og:image") || meta(html, "og:image:url") || meta(html, "twitter:image");
  if (price == null) {
    price = num(meta(html, "product:price:amount") || meta(html, "og:price:amount") || meta(html, "price"));
    currency ??= meta(html, "product:price:currency") || meta(html, "og:price:currency") || meta(html, "priceCurrency");
  }
  if (title) {
    title = title.replace(/\s+/g, " ").trim();
    // Ta bara bort " | Lekia" / " – Sprell.se" om slutet faktiskt är butikens namn
    let brand = "";
    try { const parts = new URL(base).hostname.replace(/^www\./, "").split("."); brand = (parts.length > 1 ? parts[parts.length - 2] : parts[0]).toLowerCase(); } catch { /* */ }
    const m = title.match(/^(.*\S)\s*[|–—-]\s*([^|–—-]{2,40})$/);
    if (m && brand && m[2].toLowerCase().replace(/[^a-zåäö0-9]/g, "").includes(brand.replace(/[^a-zåäö0-9]/g, ""))) title = m[1].trim();
    title = title.slice(0, 120);
  }
  if (image) { try { image = new URL(image, base).toString(); } catch { image = null; } }
  return { title, price, currency: currency ? String(currency).toUpperCase() : null, image };
}
function b64(u8: Uint8Array) { let s = ""; for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode(...u8.subarray(i, i + 0x8000)); return btoa(s); }

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const { url, code } = await req.json();
    const rr = await fetch(`${SUPA}/rest/v1/rpc/jul_role`, { method: "POST", headers: { apikey: KEY, "Content-Type": "application/json" }, body: JSON.stringify({ p_code: code ?? null }) });
    const role = await rr.json();
    if (role !== "parent" && role !== "adult") return json({ error: "ej_behorig" }, 403);
    let u: URL;
    try { u = new URL(String(url)); } catch { return json({ error: "fel_lank" }, 400); }
    if (u.protocol !== "https:" || privateHost(u.hostname)) return json({ error: "fel_lank" }, 400);
    const page = await fetch(u, { headers: { "User-Agent": UA, "Accept": "text/html,application/xhtml+xml", "Accept-Language": "sv-SE,sv;q=0.9,en;q=0.7" }, redirect: "follow", signal: AbortSignal.timeout(9000) });
    const finalHost = new URL(page.url).hostname;
    if (privateHost(finalHost)) return json({ error: "fel_lank" }, 400);
    const site = finalHost.replace(/^www\./, "");
    if (!page.ok) return json({ ok: false, status: page.status, site, title: null, price: null, currency: null, image: null });
    const html = (await page.text()).slice(0, 3_000_000);
    const info = extract(html, page.url);
    // Robotspärrar (Cloudflare m.fl.) ska inte bli ett "namn"
    if (info.title && /just a moment|attention required|access denied|captcha|are you a robot|verify you are human/i.test(info.title)) {
      return json({ ok: false, status: 403, site, title: null, price: null, currency: null, image: null });
    }
    let image: string | null = null;
    if (info.image && info.image.startsWith("https://") && !privateHost(new URL(info.image).hostname)) {
      try {
        const ir = await fetch(info.image, { headers: { "User-Agent": UA, "Accept": "image/avif,image/webp,image/png,image/jpeg,*/*" }, signal: AbortSignal.timeout(9000) });
        const ct = (ir.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
        if (ir.ok && /^image\/(jpeg|jpg|png|webp|avif|gif)$/.test(ct)) {
          const buf = new Uint8Array(await ir.arrayBuffer());
          if (buf.length < 5_000_000) image = `data:${ct === "image/jpg" ? "image/jpeg" : ct};base64,${b64(buf)}`;
        }
      } catch { /* ingen bild */ }
    }
    return json({ ok: page.ok, status: page.status, title: info.title, price: info.price, currency: info.currency, image, site });
  } catch (_e) {
    return json({ error: "kunde_inte_hamta" });
  }
});

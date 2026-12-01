/**
 * Cloudflare Worker for the Kindle 4 dashboard.
 *
 * The Kindle's 2013 wget speaks only plain HTTP, so this Worker is what makes a
 * laptop-free setup possible: it serves the rendered image over http://.
 *
 *   GET /<KEY>/dash.png  -> the dashboard image (uploaded to KV by GitHub Actions)
 *   GET /<KEY>/status    -> "OK YYYY-MM-DD HH:MM" in your time zone, so the Kindle
 *                           can set its own clock and draw a live time locally.
 *
 * Settings (Worker -> Settings -> Variables and Secrets):
 *   KEY      (Secret) a random string that acts as the URL's password
 *   TZ_NAME  (Text)   e.g. Africa/Casablanca
 * Binding (Settings -> Bindings): KV namespace named DASH
 */
export default {
  async fetch(request, env) {
    const text = (body, status = 200) =>
      new Response(body, {
        status,
        headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' },
      });

    if (!env.KEY) return text('Setup error: KEY is not set', 500);

    const parts = new URL(request.url).pathname.split('/').filter(Boolean);
    // Compare the key in constant-ish time and never reveal it.
    if (parts.length < 2 || parts[0] !== env.KEY) return text('not found', 404);

    const tz = env.TZ_NAME || 'Africa/Casablanca';

    if (parts[1] === 'status') {
      const now = new Date();
      const d = new Intl.DateTimeFormat('en-CA', {
        timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit',
      }).format(now);
      const t = new Intl.DateTimeFormat('en-GB', {
        timeZone: tz, hour: '2-digit', minute: '2-digit', hour12: false,
      }).format(now);
      return text(`OK ${d} ${t}\n`);
    }

    if (parts[1] === 'dash.png') {
      if (!env.DASH) return text('Setup error: KV binding DASH is missing', 500);
      const img = await env.DASH.get('dash.png', 'arrayBuffer');
      if (!img) return text('no image yet - run the GitHub workflow once', 404);
      return new Response(img, {
        headers: { 'content-type': 'image/png', 'cache-control': 'no-store' },
      });
    }

    return text('not found', 404);
  },
};

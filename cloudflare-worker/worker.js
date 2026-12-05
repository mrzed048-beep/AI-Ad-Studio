export default {
  async fetch(request, env) {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type, X-App-Token",
      "Access-Control-Max-Age": "86400",
      "Access-Control-Expose-Headers": "Retry-After"
    };

    const respond = (data, status = 200) =>
      new Response(JSON.stringify(data), {
        status,
        headers: { ...cors, "Content-Type": "application/json" }
      });

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: cors });
    }

    const url = new URL(request.url);
    const proxyBase = "https://agnes-proxy-production-41dfe28f.up.railway.app";
    let upstream;

    if (request.method === "POST" && url.pathname === "/v1/videos") {
      const length = Number(request.headers.get("content-length") || "0");
      if (length > 7_000_000) return respond({ error: "Request too large" }, 413);
      upstream = new URL("/v1/videos", proxyBase);
    } else if (request.method === "GET" && url.pathname.startsWith("/v1/tasks/")) {
      const videoId = decodeURIComponent(url.pathname.slice("/v1/tasks/".length));
      if (!videoId) return respond({ error: "video_id is required" }, 400);
      upstream = new URL(`/v1/tasks/${encodeURIComponent(videoId)}`, proxyBase);
    } else {
      return respond({ error: "Not found" }, 404);
    }

    let body;
    if (request.method === "POST") {
      body = await request.text();
      if (new TextEncoder().encode(body).length > 7_000_000) {
        return respond({ error: "Request too large" }, 413);
      }
    }

    try {
      const result = await fetch(upstream.toString(), {
        method: request.method,
        headers: request.method === "POST" ? { "Content-Type": "application/json" } : {},
        body
      });

      const retryAfter = result.headers.get("Retry-After");
      return new Response(result.body, {
        status: result.status,
        headers: {
          ...cors,
          "Content-Type": result.headers.get("Content-Type") || "application/json",
          ...(retryAfter ? { "Retry-After": retryAfter } : {}),
          "Cache-Control": "no-store"
        }
      });
    } catch (error) {
      console.error(JSON.stringify({
        event: "railway_proxy_fetch_failed",
        path: url.pathname,
        message: String(error).slice(0, 500)
      }));
      return respond({ error: "Could not reach video service" }, 502);
    }
  }
};

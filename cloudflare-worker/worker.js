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
    if (request.method === "GET" && url.pathname === "/") {
      return respond({ status: "ok", service: "AI Ad Studio API", endpoints: { create: "POST /v1/videos", status: "GET /agnesapi?video_id=...&model_name=agnes-video-2.5-flash" } });
    }
    let upstream;

    if (request.method === "POST" && url.pathname === "/v1/videos") {
      const length = Number(request.headers.get("content-length") || "0");
      if (length > 5_000_000) return respond({ error: "Request too large" }, 413);
      upstream = new URL("https://apihub.agnes-ai.com/v1/videos");
    } else if (request.method === "GET" && url.pathname === "/agnesapi") {
      const videoId = url.searchParams.get("video_id");
      const model = url.searchParams.get("model_name");
      if (!videoId || model !== "agnes-video-2.5-flash") {
        return respond({ error: "video_id and supported model_name are required" }, 400);
      }
      upstream = new URL("https://apihub.agnes-ai.com/agnesapi");
      upstream.searchParams.set("video_id", videoId);
      upstream.searchParams.set("model_name", model);
    } else {
      return respond({ error: "Not found" }, 404);
    }

    if (!env.AGNES_API_KEY) return respond({ error: "Server API key is not configured" }, 500);

    const headers = { "Authorization": `Bearer ${env.AGNES_API_KEY}` };
    let body;
    if (request.method === "POST") {
      headers["Content-Type"] = "application/json";
      body = await request.text();
      if (new TextEncoder().encode(body).length > 5_000_000) return respond({ error: "Request too large" }, 413);
      try {
        const payload = JSON.parse(body);
        if (payload.model !== "agnes-video-2.5-flash") return respond({ error: "Unsupported model" }, 400);
        if (payload.size !== "720P") return respond({ error: "size must be 720P" }, 400);
        if (!["text", "keyframe", "reference"].includes(payload.mode)) return respond({ error: "Invalid mode" }, 400);
        if (typeof payload.prompt !== "string" || !payload.prompt.trim() || payload.prompt.length > 5000) return respond({ error: "prompt is required and must be 5000 characters or fewer" }, 400);
        if (payload.mode === "keyframe" && !payload.first_frame && !payload.last_frame) return respond({ error: "keyframe mode requires first_frame or last_frame" }, 400);
        if (payload.mode === "reference" && !((Array.isArray(payload.images) && payload.images.length) || (Array.isArray(payload.audios) && payload.audios.length))) return respond({ error: "reference mode requires images or audios" }, 400);
      } catch {
        return respond({ error: "Invalid JSON body" }, 400);
      }
    }

    try {
      const result = await fetch(upstream.toString(), {
        method: request.method,
        headers,
        body
      });
      return new Response(result.body, {
        status: result.status,
        headers: {
          ...cors,
          "Content-Type": result.headers.get("Content-Type") || "application/json",
          ...(result.headers.get("Retry-After") ? { "Retry-After": result.headers.get("Retry-After") } : {}),
          "Cache-Control": "no-store"
        }
      });
    } catch {
      return respond({ error: "Could not reach Agnes AI" }, 502);
    }
  }
};

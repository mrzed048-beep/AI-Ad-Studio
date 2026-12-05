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
      return respond({
        status: "ok",
        service: "AI Ad Studio API",
        endpoints: {
          create: "POST /v1/videos",
          status: "GET /agnesapi?video_id=...&model_name=agnes-video-2.5-flash"
        }
      });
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
      if (new TextEncoder().encode(body).length > 5_000_000) {
        return respond({ error: "Request too large" }, 413);
      }
      try {
        const payload = JSON.parse(body);
        if (payload.model !== "agnes-video-2.5-flash") return respond({ error: "Unsupported model" }, 400);
        if (payload.size !== "720P") return respond({ error: "size must be 720P" }, 400);
        if (!["text", "keyframe", "reference"].includes(payload.mode)) return respond({ error: "Invalid mode" }, 400);
        if (typeof payload.prompt !== "string" || !payload.prompt.trim() || payload.prompt.length > 5000) {
          return respond({ error: "prompt is required and must be 5000 characters or fewer" }, 400);
        }
        if (payload.mode === "keyframe" && !payload.first_frame && !payload.last_frame) {
          return respond({ error: "keyframe mode requires first_frame or last_frame" }, 400);
        }
        if (payload.mode === "reference" && !((Array.isArray(payload.images) && payload.images.length) || (Array.isArray(payload.audios) && payload.audios.length))) {
          return respond({ error: "reference mode requires images or audios" }, 400);
        }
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

      const retryAfter = result.headers.get("Retry-After");
      const diagnostic = {
        event: "agnes_upstream_response",
        path: url.pathname,
        status: result.status,
        retryAfter,
        contentType: result.headers.get("Content-Type"),
        requestId: result.headers.get("x-request-id") || result.headers.get("request-id"),
        cfRay: result.headers.get("cf-ray")
      };

      // Log only upstream error details. Never log the submitted prompt or API key.
      if (!result.ok) {
        try {
          const errorText = await result.clone().text();
          diagnostic.bodyLength = errorText.length;
          try {
            const errorJson = JSON.parse(errorText);
            const allowedKeys = ["error", "message", "code", "detail", "type", "error_description", "retry_after"];
            for (const key of allowedKeys) {
              const value = errorJson && errorJson[key];
              if (typeof value === "string" || typeof value === "number") {
                diagnostic[key] = String(value).slice(0, 500);
              } else if (value && typeof value === "object" && !Array.isArray(value)) {
                for (const nestedKey of ["message", "code", "type"]) {
                  const nestedValue = value[nestedKey];
                  if (typeof nestedValue === "string" || typeof nestedValue === "number") {
                    diagnostic[`error_${nestedKey}`] = String(nestedValue).slice(0, 500);
                  }
                }
              }
            }
          } catch {
            diagnostic.bodyPreview = errorText.slice(0, 500);
          }
        } catch (logError) {
          diagnostic.bodyReadError = String(logError).slice(0, 200);
        }
      }

      console.log(JSON.stringify(diagnostic));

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
        event: "agnes_upstream_fetch_failed",
        path: url.pathname,
        message: String(error).slice(0, 500)
      }));
      return respond({ error: "Could not reach Agnes AI" }, 502);
    }
  }
};

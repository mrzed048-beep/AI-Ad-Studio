import http from "node:http";

const PORT = Number(process.env.PORT || 3000);
const UPSTREAM = "https://apihub.agnes-ai.com";
const MODEL = "agnes-video-2.5-flash";
const MAX_BODY = 5_000_000;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, X-App-Token",
  "Access-Control-Expose-Headers": "Retry-After",
  "Access-Control-Max-Age": "86400"
};

function sendJson(res, status, data, extra = {}) {
  res.writeHead(status, {
    ...corsHeaders,
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
    ...extra
  });
  res.end(JSON.stringify(data));
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY) throw new Error("BODY_TOO_LARGE");
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

const server = http.createServer(async (req, res) => {
  if (req.method === "OPTIONS") {
    res.writeHead(204, corsHeaders);
    return res.end();
  }

  const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);

  if (req.method === "GET" && url.pathname === "/") {
    return sendJson(res, 200, {
      status: "ok",
      service: "AI Ad Studio Agnes Proxy",
      endpoints: {
        create: "POST /v1/videos",
        status: "GET /agnesapi?video_id=...&model_name=agnes-video-2.5-flash"
      }
    });
  }

  let upstreamUrl;
  if (req.method === "POST" && url.pathname === "/v1/videos") {
    const length = Number(req.headers["content-length"] || 0);
    if (length > MAX_BODY) return sendJson(res, 413, { error: "Request too large" });
    upstreamUrl = new URL("/v1/videos", UPSTREAM);
  } else if (req.method === "GET" && url.pathname === "/agnesapi") {
    const videoId = url.searchParams.get("video_id");
    const model = url.searchParams.get("model_name");
    if (!videoId || model !== MODEL) {
      return sendJson(res, 400, { error: "video_id and supported model_name are required" });
    }
    upstreamUrl = new URL("/agnesapi", UPSTREAM);
    upstreamUrl.searchParams.set("video_id", videoId);
    upstreamUrl.searchParams.set("model_name", model);
  } else {
    return sendJson(res, 404, { error: "Not found" });
  }

  const apiKey = process.env.AGNES_API_KEY;
  if (!apiKey) return sendJson(res, 500, { error: "Server API key is not configured" });

  let body;
  if (req.method === "POST") {
    try {
      body = await readBody(req);
    } catch (error) {
      if (error.message === "BODY_TOO_LARGE") {
        req.resume();
        return sendJson(res, 413, { error: "Request too large" });
      }
      return sendJson(res, 400, { error: "Could not read request body" });
    }

    try {
      const payload = JSON.parse(body);
      if (payload.model !== MODEL) return sendJson(res, 400, { error: "Unsupported model" });
      if (payload.size !== "720P") return sendJson(res, 400, { error: "size must be 720P" });
      if (!["text", "keyframe", "reference"].includes(payload.mode)) {
        return sendJson(res, 400, { error: "Invalid mode" });
      }
      if (typeof payload.prompt !== "string" || !payload.prompt.trim() || payload.prompt.length > 5000) {
        return sendJson(res, 400, { error: "prompt is required and must be 5000 characters or fewer" });
      }
      if (payload.mode === "keyframe" && !payload.first_frame && !payload.last_frame) {
        return sendJson(res, 400, { error: "keyframe mode requires first_frame or last_frame" });
      }
      if (payload.mode === "reference" &&
          !((Array.isArray(payload.images) && payload.images.length) ||
            (Array.isArray(payload.audios) && payload.audios.length))) {
        return sendJson(res, 400, { error: "reference mode requires images or audios" });
      }
    } catch {
      return sendJson(res, 400, { error: "Invalid JSON body" });
    }
  }

  try {
    const headers = { "Authorization": `Bearer ${apiKey}` };
    if (req.method === "POST") headers["Content-Type"] = "application/json";

    const upstreamResponse = await fetch(upstreamUrl, {
      method: req.method,
      headers,
      body: req.method === "POST" ? body : undefined
    });

    const responseHeaders = {
      ...corsHeaders,
      "Content-Type": upstreamResponse.headers.get("content-type") || "application/json",
      "Cache-Control": "no-store"
    };
    const retryAfter = upstreamResponse.headers.get("retry-after");
    if (retryAfter) responseHeaders["Retry-After"] = retryAfter;

    const responseBody = Buffer.from(await upstreamResponse.arrayBuffer());
    if (upstreamResponse.status >= 400) {
      const preview = responseBody.toString("utf8").slice(0, 300).replace(/[\\r\\n\\t]+/g, " ");
      console.error("agnes_upstream_error", JSON.stringify({
        method: req.method,
        status: upstreamResponse.status,
        contentType: upstreamResponse.headers.get("content-type") || "",
        retryAfter: retryAfter || null,
        requestId: upstreamResponse.headers.get("cf-ray") || upstreamResponse.headers.get("x-request-id") || null,
        bodyLength: responseBody.length,
        bodyPreview: preview
      }));
    }
    res.writeHead(upstreamResponse.status, responseHeaders);
    res.end(responseBody);
  } catch {
    return sendJson(res, 502, { error: "Could not reach Agnes AI" });
  }
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`AI Ad Studio proxy listening on port ${PORT}`);
});

import http from "node:http";

const PORT = Number(process.env.PORT || 3000);
const RUNWAY_API = "https://api.dev.runwayml.com";
const RUNWAY_VERSION = "2024-11-06";
const DEFAULT_MODEL = process.env.RUNWAY_MODEL || "seedance2_5";
const MAX_BODY = 7_000_000;
const MAX_DATA_URI = 5_242_880;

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

function runwayHeaders(apiKey, json = false) {
  return {
    "Authorization": `Bearer ${apiKey}`,
    "X-Runway-Version": RUNWAY_VERSION,
    ...(json ? { "Content-Type": "application/json" } : {})
  };
}

function runwayErrorPayload(data, status) {
  const message = data?.error?.message || data?.message || data?.error || `Runway API error (HTTP ${status})`;
  return { error: { code: data?.error?.code || data?.code || "RUNWAY_REQUEST_FAILED", message } };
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
      service: "AI Ad Studio Runway Proxy",
      provider: "Runway",
      endpoints: {
        create: "POST /v1/videos",
        status: "GET /agnesapi?video_id=<task_id>"
      },
      configured: Boolean(process.env.RUNWAYML_API_SECRET)
    });
  }

  const apiKey = process.env.RUNWAYML_API_SECRET;
  if (!apiKey) {
    return sendJson(res, 503, {
      error: {
        code: "RUNWAY_API_KEY_MISSING",
        message: "Runway API key is not configured. Add RUNWAYML_API_SECRET to Railway service variables."
      }
    });
  }

  if (req.method === "POST" && url.pathname === "/v1/videos") {
    const length = Number(req.headers["content-length"] || 0);
    if (length > MAX_BODY) return sendJson(res, 413, { error: "Request too large" });

    let payload;
    try {
      payload = JSON.parse(await readBody(req));
    } catch (error) {
      if (error.message === "BODY_TOO_LARGE") {
        req.resume();
        return sendJson(res, 413, { error: "Request too large" });
      }
      return sendJson(res, 400, { error: "Invalid JSON body" });
    }

    const promptText = String(payload.prompt || "").trim();
    if (!promptText) return sendJson(res, 400, { error: "prompt is required" });
    if (promptText.length > 1000) {
      return sendJson(res, 400, { error: "Runway prompt limit is 1000 characters. Shorten the ad description." });
    }

    const requestedDuration = Number.parseInt(payload.seconds, 10) || 8;
    const duration = Math.max(4, Math.min(12, requestedDuration));
    const ratio = payload.aspect_ratio === "9:16" ? "720:1280" : "1280:720";
    const imageBase64 = typeof payload.first_frame === "string" ? payload.first_frame : "";
    const model = process.env.RUNWAY_MODEL || DEFAULT_MODEL;

    let endpoint;
    let runwayPayload;
    if (imageBase64) {
      const promptImage = imageBase64.startsWith("data:image/")
        ? imageBase64
        : `data:image/jpeg;base64,${imageBase64}`;
      if (promptImage.length > MAX_DATA_URI) {
        return sendJson(res, 413, { error: "Image is too large for Runway. Choose a smaller photo." });
      }
      endpoint = "/v1/image_to_video";
      runwayPayload = {
        model,
        promptImage,
        promptText,
        position: "first",
        ratio,
        duration
      };
    } else {
      endpoint = "/v1/text_to_video";
      runwayPayload = {
        model,
        promptText,
        ratio,
        duration
      };
    }

    try {
      const upstream = await fetch(`${RUNWAY_API}${endpoint}`, {
        method: "POST",
        headers: runwayHeaders(apiKey, true),
        body: JSON.stringify(runwayPayload)
      });
      const text = await upstream.text();
      let data;
      try { data = JSON.parse(text); } catch { data = { message: text.slice(0, 1000) }; }

      if (!upstream.ok) {
        console.error("runway_create_error", JSON.stringify({
          status: upstream.status,
          code: data?.error?.code || data?.code || null,
          message: data?.error?.message || data?.message || "Runway request failed"
        }));
        return sendJson(res, upstream.status, runwayErrorPayload(data, upstream.status), {
          ...(upstream.headers.get("retry-after") ? { "Retry-After": upstream.headers.get("retry-after") } : {})
        });
      }

      if (!data.id) return sendJson(res, 502, { error: "Runway did not return a task ID" });
      return sendJson(res, 200, {
        video_id: data.id,
        id: data.id,
        task_id: data.id,
        provider: "runway",
        status: data.status || "PENDING"
      });
    } catch (error) {
      console.error("runway_create_network_error", String(error).slice(0, 300));
      return sendJson(res, 502, { error: "Could not reach Runway API" });
    }
  }

  if (req.method === "GET" && (url.pathname === "/agnesapi" || url.pathname.startsWith("/v1/tasks/"))) {
    const taskId = url.pathname.startsWith("/v1/tasks/")
      ? decodeURIComponent(url.pathname.slice("/v1/tasks/".length))
      : url.searchParams.get("video_id");
    if (!taskId || !/^[a-zA-Z0-9-]{8,100}$/.test(taskId)) {
      return sendJson(res, 400, { error: "A valid video_id is required" });
    }

    try {
      const upstream = await fetch(`${RUNWAY_API}/v1/tasks/${encodeURIComponent(taskId)}`, {
        method: "GET",
        headers: runwayHeaders(apiKey)
      });
      const text = await upstream.text();
      let data;
      try { data = JSON.parse(text); } catch { data = { message: text.slice(0, 1000) }; }

      if (!upstream.ok) {
        return sendJson(res, upstream.status, runwayErrorPayload(data, upstream.status), {
          ...(upstream.headers.get("retry-after") ? { "Retry-After": upstream.headers.get("retry-after") } : {})
        });
      }

      const status = String(data.status || "").toUpperCase();
      const outputUrl = Array.isArray(data.output) ? data.output.find(item => typeof item === "string") : null;
      const normalizedStatus =
        status === "SUCCEEDED" ? "completed" :
        status === "FAILED" || status === "CANCELED" || status === "CANCELLED" ? "failed" :
        "processing";

      return sendJson(res, 200, {
        video_id: data.id || taskId,
        status: normalizedStatus,
        url: outputUrl,
        video_url: outputUrl,
        error: data.failure || data.error || (normalizedStatus === "failed" ? "Runway task failed" : null),
        provider: "runway",
        progress: data.progress
      });
    } catch (error) {
      console.error("runway_status_network_error", String(error).slice(0, 300));
      return sendJson(res, 502, { error: "Could not reach Runway API" });
    }
  }

  return sendJson(res, 404, { error: "Not found" });
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`AI Ad Studio Runway proxy listening on port ${PORT}`);
});

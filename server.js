import http from "node:http";
import { randomUUID } from "node:crypto";

const PORT = Number(process.env.PORT || 3000);
const API_BASE = "https://api.magichour.ai";
const DEFAULT_MODEL = process.env.MAGIC_HOUR_MODEL || "ltx-2.5";
const MAX_BODY = 7_000_000;
const MAX_IMAGE_BYTES = 5_242_880;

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

function apiHeaders(apiKey, json = false) {
  return {
    "Authorization": `Bearer ${apiKey}`,
    ...(json ? { "Content-Type": "application/json" } : {})
  };
}

async function readUpstream(response) {
  const raw = await response.text();
  try { return JSON.parse(raw); }
  catch { return { message: raw.slice(0, 1000) }; }
}

function upstreamError(data, status) {
  return {
    error: {
      code: data?.code || "MAGIC_HOUR_REQUEST_FAILED",
      message: data?.message || `Magic Hour API error (HTTP ${status})`,
      ...(data?.credits_available !== undefined ? { credits_available: data.credits_available } : {}),
      ...(data?.credits_required !== undefined ? { credits_required: data.credits_required } : {})
    }
  };
}

function parseImageData(value) {
  if (typeof value !== "string" || !value) return null;
  const match = value.match(/^data:(image\/(?:png|jpeg|jpg|webp|heic|heif|avif));base64,([A-Za-z0-9+/=\r\n]+)$/i);
  if (!match) {
    const cleaned = value.replace(/\s/g, "");
    if (!/^[A-Za-z0-9+/=]+$/.test(cleaned)) throw new Error("INVALID_IMAGE_DATA");
    return { mime: "image/jpeg", extension: "jpg", buffer: Buffer.from(cleaned, "base64") };
  }
  const mime = match[1].toLowerCase() === "image/jpg" ? "image/jpeg" : match[1].toLowerCase();
  const extension = mime.split("/")[1] === "jpeg" ? "jpg" : mime.split("/")[1];
  return { mime, extension, buffer: Buffer.from(match[2].replace(/\s/g, ""), "base64") };
}

async function magicRequest(path, apiKey, options = {}) {
  return fetch(`${API_BASE}${path}`, {
    ...options,
    headers: { ...apiHeaders(apiKey, Boolean(options.body)), ...(options.headers || {}) }
  });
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
      service: "AI Ad Studio Magic Hour Proxy",
      provider: "Magic Hour",
      endpoints: {
        create: "POST /v1/videos",
        status: "GET /agnesapi?video_id=<project_id>"
      },
      configured: Boolean(process.env.MAGIC_HOUR_API_KEY)
    });
  }

  // Non-billable credential check: requests an upload URL only; it does not upload media or create a video.
  if (req.method === "GET" && url.pathname === "/health/magic-hour") {
    const healthApiKey = process.env.MAGIC_HOUR_API_KEY;
    if (!healthApiKey) {
      return sendJson(res, 503, { status: "not_configured", provider: "Magic Hour" });
    }
    try {
      const checkResponse = await magicRequest("/v1/files/upload-urls", healthApiKey, {
        method: "POST",
        body: JSON.stringify({ items: [{ type: "image", extension: "png" }] })
      });
      const checkData = await readUpstream(checkResponse);
      if (!checkResponse.ok) {
        const status = checkResponse.status === 401 ? "unauthorized" :
          checkResponse.status === 403 ? "forbidden" : "api_error";
        return sendJson(res, checkResponse.status, {
          status, provider: "Magic Hour",
          code: checkData?.code || null,
          message: checkData?.message || `Magic Hour API returned HTTP ${checkResponse.status}`
        });
      }
      const uploadItem = checkData?.items?.[0];
      if (!uploadItem?.upload_url || !uploadItem?.file_path) {
        return sendJson(res, 502, {
          status: "unexpected_response", provider: "Magic Hour",
          message: "Magic Hour accepted the request but returned no upload URL."
        });
      }
      return sendJson(res, 200, {
        status: "authenticated",
        provider: "Magic Hour",
        api: "reachable",
        uploadUrlTest: "passed",
        billing: "No video created; no generation credits used."
      });
    } catch (error) {
      console.error("magic_hour_health_error", String(error).slice(0, 250));
      return sendJson(res, 502, {
        status: "connection_error", provider: "Magic Hour",
        message: "Could not reach Magic Hour API."
      });
    }
  }

  const apiKey = process.env.MAGIC_HOUR_API_KEY;
  if (!apiKey) {
    return sendJson(res, 503, {
      error: {
        code: "MAGIC_HOUR_API_KEY_MISSING",
        message: "Add MAGIC_HOUR_API_KEY to Railway service variables."
      }
    });
  }

  if (req.method === "POST" && url.pathname === "/v1/videos") {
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

    const prompt = String(payload.prompt || "").trim();
    if (!prompt) return sendJson(res, 400, { error: "prompt is required" });
    if (prompt.length > 2000) return sendJson(res, 400, { error: "Prompt is too long (maximum 2000 characters)." });

    let image;
    try {
      image = parseImageData(payload.first_frame);
    } catch {
      return sendJson(res, 400, { error: "Invalid image data. Please select the image again." });
    }

    if (!image) {
      return sendJson(res, 400, {
        error: {
          code: "IMAGE_REQUIRED",
          message: "Magic Hour integration currently requires a source image. Please select an image."
        }
      });
    }
    if (!image.buffer.length || image.buffer.length > MAX_IMAGE_BYTES) {
      return sendJson(res, 413, { error: "Image must be smaller than 5 MB. Choose a smaller photo." });
    }

    const requestedDuration = Number.parseInt(payload.seconds, 10) || 5;
    const duration = Math.max(1, Math.min(10, requestedDuration));
    const model = process.env.MAGIC_HOUR_MODEL || DEFAULT_MODEL;

    try {
      // Obtain a temporary upload URL, then upload the selected image to Magic Hour storage.
      const uploadResponse = await magicRequest("/v1/files/upload-urls", apiKey, {
        method: "POST",
        body: JSON.stringify({ items: [{ type: "image", extension: image.extension }] })
      });
      const uploadData = await readUpstream(uploadResponse);
      if (!uploadResponse.ok) {
        return sendJson(res, uploadResponse.status, upstreamError(uploadData, uploadResponse.status));
      }
      const uploadItem = uploadData?.items?.[0];
      if (!uploadItem?.upload_url || !uploadItem?.file_path) {
        return sendJson(res, 502, { error: "Magic Hour did not return an image upload URL." });
      }

      const putResponse = await fetch(uploadItem.upload_url, {
        method: "PUT",
        headers: { "Content-Type": image.mime },
        body: image.buffer
      });
      if (!putResponse.ok) {
        return sendJson(res, 502, { error: "Could not upload the selected image to Magic Hour." });
      }

      // This is the billable generation request. A unique idempotency key prevents duplicate charges on retries.
      const createResponse = await magicRequest("/v1/image-to-video", apiKey, {
        method: "POST",
        headers: { "Idempotency-Key": randomUUID() },
        body: JSON.stringify({
          name: String(payload.title || "AI Ad Studio video").slice(0, 120),
          end_seconds: duration,
          model,
          resolution: "480p",
          audio: false,
          style: { prompt },
          assets: { image_file_path: uploadItem.file_path }
        })
      });
      const createData = await readUpstream(createResponse);
      if (!createResponse.ok) {
        console.error("magic_hour_create_error", JSON.stringify({
          status: createResponse.status,
          code: createData?.code || null,
          message: createData?.message || "Magic Hour request failed"
        }));
        return sendJson(res, createResponse.status, upstreamError(createData, createResponse.status), {
          ...(createResponse.headers.get("retry-after") ? { "Retry-After": createResponse.headers.get("retry-after") } : {})
        });
      }
      if (!createData.id) return sendJson(res, 502, { error: "Magic Hour did not return a project ID." });

      return sendJson(res, 200, {
        video_id: createData.id,
        id: createData.id,
        task_id: createData.id,
        provider: "magic-hour",
        status: "queued",
        credits_charged: createData.credits_charged ?? null
      });
    } catch (error) {
      console.error("magic_hour_create_network_error", String(error).slice(0, 300));
      return sendJson(res, 502, { error: "Could not reach Magic Hour API." });
    }
  }

  if (req.method === "GET" && (url.pathname === "/agnesapi" || url.pathname.startsWith("/v1/tasks/"))) {
    const projectId = url.pathname.startsWith("/v1/tasks/")
      ? decodeURIComponent(url.pathname.slice("/v1/tasks/".length))
      : url.searchParams.get("video_id");
    if (!projectId || !/^[a-zA-Z0-9_-]{6,120}$/.test(projectId)) {
      return sendJson(res, 400, { error: "A valid video_id is required." });
    }

    try {
      const statusResponse = await magicRequest(`/v1/video-projects/${encodeURIComponent(projectId)}`, apiKey);
      const data = await readUpstream(statusResponse);
      if (!statusResponse.ok) {
        return sendJson(res, statusResponse.status, upstreamError(data, statusResponse.status), {
          ...(statusResponse.headers.get("retry-after") ? { "Retry-After": statusResponse.headers.get("retry-after") } : {})
        });
      }

      const rawStatus = String(data.status || "").toLowerCase();
      const normalizedStatus =
        rawStatus === "complete" ? "completed" :
        rawStatus === "error" || rawStatus === "canceled" ? "failed" :
        "processing";
      const outputUrl = Array.isArray(data.downloads) ? data.downloads.find(item => item && typeof item.url === "string")?.url : null;

      return sendJson(res, 200, {
        video_id: data.id || projectId,
        status: normalizedStatus,
        url: outputUrl,
        video_url: outputUrl,
        error: data.error || (normalizedStatus === "failed" ? "Magic Hour video generation failed." : null),
        provider: "magic-hour",
        credits_charged: data.credits_charged ?? null
      });
    } catch (error) {
      console.error("magic_hour_status_network_error", String(error).slice(0, 300));
      return sendJson(res, 502, { error: "Could not reach Magic Hour API." });
    }
  }

  return sendJson(res, 404, { error: "Not found" });
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`AI Ad Studio Magic Hour proxy listening on port ${PORT}`);
});

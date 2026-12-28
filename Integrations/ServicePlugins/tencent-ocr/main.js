"use strict";

const service = require("./service");
const tencent = require("./tencent-cloud");
const provider = {product: "ocr", action: "GeneralAccurateOCR", version: "2018-11-19"};
const languages = ["auto", "zh-Hans", "zh-Hant", "en"];

const timeoutError = "Tencent Cloud OCR timed out.";
const recognitionError = "Tencent Cloud OCR could not recognize the image.";

function providerError(code, status) {
  if (status === 401 || status === 403 || /^(AuthFailure|UnauthorizedOperation)(\.|$)/.test(code)) {
    return "Tencent Cloud OCR denied the request. Check the SecretId, SecretKey, and OCR permissions.";
  }
  if (status === 429 || /^RequestLimitExceeded(\.|$)/.test(code)) return "Tencent Cloud OCR rate-limited the request.";
  if (code === "FailedOperation.EngineRecognizeTimeout" || status === 408 || status === 504) return timeoutError;
  if (code === "FailedOperation.ImageNoText") return "No text was detected.";
  if (code === "FailedOperation.UnOpenError" || /^(ResourceUnavailable|ResourcesSoldOut)(\.|$)/.test(code)) {
    return "Check Tencent Cloud OCR service activation and available quota.";
  }
  return recognitionError;
}

async function recognize(body, credentials, cancelSignal) {
  let reply;
  try {
    reply = await tencent.request(provider, body, credentials, cancelSignal);
  } catch (error) {
    const permission = "This plugin has no HTTPS permission for that destination.";
    if (error?.message === permission) throw Error(permission);
    if (error?.code === -1001) throw Error(timeoutError);
    if (error?.code === -999) throw Error("Tencent Cloud OCR was canceled.");
    throw Error(recognitionError);
  }
  const status = reply?.response?.statusCode;
  const result = reply?.data?.Response;
  if (!(status >= 200 && status < 300) || result?.Error) {
    const code = typeof result?.Error?.Code === "string" ? result.Error.Code : "";
    throw Error(providerError(code, status));
  }
  if (!Array.isArray(result?.TextDetections)) throw Error(recognitionError);
  return result.TextDetections;
}

function paragraphNumber(metadata) {
  if (typeof metadata !== "string" || metadata.length > 4096) return undefined;
  try {
    const number = JSON.parse(metadata)?.Parag?.ParagNo;
    if (Number.isSafeInteger(number) && number >= 0) return number;
  } catch (_) {}
}

function encompassingBox(lines) {
  if (!lines.every(line => line.boundingBox)) return undefined;
  const points = lines.flatMap(line => line.boundingBox.points);
  const x = points.map(point => point.x), y = points.map(point => point.y);
  const left = Math.min(...x), right = Math.max(...x), top = Math.min(...y), bottom = Math.max(...y);
  return {points: [{x: left, y: top}, {x: right, y: top}, {x: right, y: bottom}, {x: left, y: bottom}]};
}

function paragraphsFrom(rows) {
  const paragraphs = new Map();
  let current;
  for (const {line, metadata} of rows) {
    const number = paragraphNumber(metadata);
    if (number === undefined) return undefined;
    if (number !== current) {
      // Keep provider order when metadata is inconsistent between columns.
      if (paragraphs.has(number) || rows.length + paragraphs.size >= 767) return undefined;
      paragraphs.set(number, []);
      current = number;
    }
    paragraphs.get(number).push(line);
  }
  return Array.from(paragraphs.values(), texts => ({texts, boundingBox: encompassingBox(texts)}));
}

exports.supportLanguages = () => languages;
exports.supportBoundingBox = () => true;
exports.ocr = async function(query, finish) {
  const credentials = tencent.credentials();
  if (!languages.includes(query.from ?? "auto")) throw Error("Select Chinese, English, or Auto Detect for Tencent Cloud OCR.");
  const image = query.image?.toBase64();
  if (typeof image !== "string" || !image.length) throw Error("Select an image for Tencent Cloud OCR.");
  const body = JSON.stringify({ImageBase64: image});
  if (body.length > 8 * 1024 * 1024) throw Error("The encoded image exceeds the 8 MB request limit.");
  const detections = await recognize(body, credentials, query.cancelSignal);
  const layout = query.wantsOCRLayout === true ||
    (query.wantsOCRLayout === undefined && Number.isInteger(query.pixelWidth) && Number.isInteger(query.pixelHeight));
  const rows = [];
  for (const detection of detections) {
    const text = detection?.DetectedText;
    if (typeof text !== "string" || !text.trim()) continue;
    const line = {text};
    if (layout && Array.isArray(detection.Polygon)) {
      const vertices = detection.Polygon.map(vertex => [vertex?.X, vertex?.Y]);
      line.boundingBox = service.pixelPolygon(vertices, query.pixelWidth, query.pixelHeight);
    }
    rows.push({line, metadata: detection.AdvancedInfo});
  }
  if (!rows.length) throw Error("No text was detected.");
  if (layout) {
    const paragraphInfos = paragraphsFrom(rows);
    if (paragraphInfos?.length) {
      finish({result: {regionInfos: [{paragraphInfos}]}});
      return;
    }
  }
  finish({result: {texts: rows.map(row => row.line)}});
};

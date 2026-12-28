"use strict";

const service = require("./service");
const volcengine = require("./volcengine");
const provider = {host: "visual.volcengineapi.com", product: "cv", action: "MultiLanguageOCR",
  version: "2022-08-31", contentType: "application/x-www-form-urlencoded"};

exports.supportLanguages = () => ["auto"];
exports.supportBoundingBox = () => true;
exports.ocr = async function(query, finish) {
  const image = query.image?.toBase64();
  if (typeof image !== "string" || !image.length) throw Error("Select an image for Volcengine OCR.");
  const {pixelWidth: width, pixelHeight: height} = query;
  const hasDimensions = width != null || height != null;
  const validSize = [width, height].every(side => Number.isInteger(side) && side >= 256 && side <= 2048);
  if (hasDimensions && !validSize) throw Error("Volcengine OCR accepts images from 256 to 2048 pixels on each side.");
  const body = "image_base64=" + encodeURIComponent(image);
  if (body.length > 8 * 1024 * 1024) throw Error("The encoded image exceeds the 8 MB request limit.");

  const response = await volcengine.request(provider, body, query.cancelSignal);
  const status = response?.response?.statusCode;
  const result = response?.data;
  if (volcengine.isAccessError(status, result?.ResponseMetadata?.Error?.Code)) {
    throw Error("Volcengine denied the OCR request. Check the access keys and OCR permissions.");
  }
  if (status === 429) throw Error("Volcengine rate-limited the OCR request.");
  const rows = result?.data?.ocr_infos;
  if (!(status >= 200 && status < 300) || result?.code !== 10000 || !Array.isArray(rows)) {
    throw Error("Volcengine could not recognize the image.");
  }
  const layout = query.wantsOCRLayout !== false && validSize;
  const texts = [];
  for (const row of rows) {
    if (typeof row?.text !== "string" || !row.text.trim()) continue;
    const line = {text: row.text};
    if (layout) line.boundingBox = service.pixelPolygon(row.rect, width, height);
    texts.push(line);
  }
  if (!texts.length) throw Error("No text was detected.");
  finish({result: {texts}});
};

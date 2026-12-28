"use strict";

const service = require("./service");

const host = "https://aip.baidubce.com";
const languageCodes = {
  auto: "CHN_ENG", "zh-Hans": "CHN_ENG", "zh-Hant": "CHN_ENG", en: "ENG",
  ja: "JAP", ko: "KOR", fr: "FRE", es: "SPA", pt: "POR", de: "GER", it: "ITA", ru: "RUS"
};

async function postForm(url, fields, failure) {
  const body = Object.entries(fields).map(([key, value]) => key + "=" + encodeURIComponent(value)).join("&");
  try {
    const reply = await $http.request({
      method: "POST", url, header: {"Content-Type": "application/x-www-form-urlencoded"}, body
    });
    const status = reply?.response?.statusCode;
    if (status >= 200 && status < 300 && reply.data && typeof reply.data === "object") return reply.data;
  } catch (error) {
    const permission = "This plugin has no HTTPS permission for that destination.";
    if (error?.message === permission) throw Error(permission);
  }
  throw Error(failure);
}

function validImageDimensions(width, height) {
  return Number.isInteger(width) && Number.isInteger(height) &&
    Math.min(width, height) >= 15 && Math.max(width, height) <= 4096;
}

function normalizedPoint(x, y, width, height) {
  if (Number.isInteger(x) && Number.isInteger(y) && x >= 0 && y >= 0 && x <= width && y <= height) {
    return {x: x / width, y: y / height};
  }
}

function rectangle(minX, minY, maxX, maxY) {
  return {points: [{x: minX, y: minY}, {x: maxX, y: minY}, {x: maxX, y: maxY}, {x: minX, y: maxY}]};
}

function lineBox(location, width, height) {
  if (!location || !validImageDimensions(width, height)) return undefined;
  const {left, top, width: boxWidth, height: boxHeight} = location;
  if (!Number.isInteger(boxWidth) || !Number.isInteger(boxHeight) || boxWidth <= 0 || boxHeight <= 0) return undefined;
  const origin = normalizedPoint(left, top, width, height);
  const corner = normalizedPoint(left + boxWidth, top + boxHeight, width, height);
  if (origin && corner) return rectangle(origin.x, origin.y, corner.x, corner.y);
}

function paragraphBox(vertices, texts, width, height) {
  if (!validImageDimensions(width, height)) return undefined;
  if (Array.isArray(vertices) && vertices.length === 4) {
    const points = vertices.map(vertex => normalizedPoint(vertex?.x, vertex?.y, width, height));
    if (points.every(Boolean) && new Set(points.map(point => point.x + ":" + point.y)).size === 4) {
      const [first, second, ...rest] = points;
      const hasArea = rest.some(point => Math.abs((second.x - first.x) * (point.y - first.y) -
        (second.y - first.y) * (point.x - first.x)) > 1e-12);
      if (hasArea) return {points};
    }
  }
  if (texts.every(line => line.boundingBox)) {
    const points = texts.flatMap(line => line.boundingBox.points);
    const xs = points.map(point => point.x), ys = points.map(point => point.y);
    return rectangle(Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys));
  }
}

function paragraphsFrom(groups, lines, lineCount, width, height) {
  if (!Array.isArray(groups) || groups.length + lineCount > 767) return undefined;
  const seen = new Set();
  const paragraphs = [];
  for (const group of groups) {
    const indexes = group?.words_result_idx;
    if (!Array.isArray(indexes) || !indexes.length) return undefined;
    const texts = [];
    for (const index of indexes) {
      if (!Number.isInteger(index) || index < 0 || index >= lines.length || seen.has(index)) return undefined;
      seen.add(index);
      if (lines[index]) texts.push(lines[index]);
    }
    if (texts.length) {
      paragraphs.push({texts, boundingBox: paragraphBox(group.vertexes_location, texts, width, height)});
    }
  }
  return lines.every((line, index) => !line || seen.has(index)) ? paragraphs : undefined;
}

exports.supportLanguages = () => Object.keys(languageCodes);
exports.supportBoundingBox = () => true;
exports.ocr = async function(query, finish) {
  const key = service.required("key", "a Baidu OCR API key");
  const secret = service.required("secret", "a Baidu OCR secret key");
  const from = query.from ?? "auto";
  if (!Object.prototype.hasOwnProperty.call(languageCodes, from)) throw Error("Select a language supported by Baidu OCR.");
  const {pixelWidth: width, pixelHeight: height} = query;
  const hasDimensions = width != null || height != null;
  const layout = query.wantsOCRLayout === true || (query.wantsOCRLayout === undefined && hasDimensions);
  if (hasDimensions && !validImageDimensions(width, height)) throw Error("Baidu OCR accepts images from 15 to 4096 pixels on each side.");
  const image = query.image?.toBase64();
  if (typeof image !== "string" || !image.length || encodeURIComponent(image).length > 8_000_000) {
    throw Error("Select an image that fits the Baidu OCR 8 MB encoded limit.");
  }

  const authorizationError = "Baidu OCR could not authenticate. Check the API key and secret key.";
  const authorization = await postForm(host + "/oauth/2.0/token",
    {grant_type: "client_credentials", client_id: key, client_secret: secret}, authorizationError);
  const token = authorization?.access_token;
  if (authorization?.error || typeof token !== "string" || token.length > 4096 || !/^[!-~]+$/.test(token)) {
    throw Error(authorizationError);
  }

  const fields = {image, language_type: languageCodes[from]};
  if (layout) {
    fields.paragraph = "true";
    fields.vertexes_location = "true";
  }
  const recognitionError = "Baidu OCR could not recognize the image. Check access to Standard with Positions and available quota.";
  const result = await postForm(host + "/rest/2.0/ocr/v1/general?access_token=" + encodeURIComponent(token), fields, recognitionError);
  if (result.error_code || !Array.isArray(result.words_result)) throw Error(recognitionError);
  const lines = result.words_result.map(item => {
    if (typeof item?.words !== "string" || !item.words.trim()) return undefined;
    const text = {text: item.words};
    if (layout) text.boundingBox = lineBox(item.location, width, height);
    return text;
  });
  const texts = lines.filter(Boolean);
  if (!texts.length) throw Error("No text was detected.");
  if (layout) {
    const paragraphInfos = paragraphsFrom(result.paragraphs_result, lines, texts.length, width, height);
    if (paragraphInfos?.length) {
      finish({result: {regionInfos: [{paragraphInfos}]}});
      return;
    }
  }
  finish({result: {texts}});
};

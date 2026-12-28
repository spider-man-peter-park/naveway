"use strict";

const service = require("./service");
const tencent = require("./tencent-image");
const aliases = {"zh-Hans": "zh", "zh-Hant": "zh-TW"};
const languages = ["auto", "zh-Hans", "zh-Hant", "en", "ja", "ko", "ru", "fr", "de", "it", "es", "pt", "ms", "th", "vi"];

exports.supportLanguages = () => languages;
exports.supportBoundingBox = () => true;
exports.ocr = async (query, finish) => {
  const source = query.from ?? "auto";
  if (!languages.includes(source)) throw Error("Select a language supported by Tencent Cloud Image Translation OCR.");
  const image = query.image?.toBase64();
  if (typeof image !== "string" || !image.length || image.length > 4 * 1024 * 1024) {
    throw Error("Choose a readable image within the Tencent Cloud upload limit.");
  }
  const project = String($option.project || "0").trim();
  if (!/^\d{1,15}$/.test(project)) throw Error("Enter a valid Tencent Cloud project ID.");
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  const session = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
  const target = source === "en" ? "zh" : "en";
  const result = await tencent.request("ImageTranslate", {
    SessionUuid: session, Scene: "doc", Data: image, Source: service.code(source, aliases), Target: target, ProjectId: Number(project)
  }, query.cancelSignal);
  if (result.SessionUuid !== session || !Array.isArray(result.ImageRecord?.Value)) {
    throw Error("Tencent Cloud Image Translation returned an invalid OCR result.");
  }
  const layout = query.wantsOCRLayout === true ||
    (query.wantsOCRLayout === undefined && Number.isInteger(query.pixelWidth) && Number.isInteger(query.pixelHeight));
  const texts = [];
  for (const row of result.ImageRecord.Value) {
    if (typeof row?.SourceText !== "string" || !row.SourceText.trim()) continue;
    const text = {text: row.SourceText};
    if (layout && [row.X, row.Y, row.W, row.H].every(Number.isFinite) && row.W > 0 && row.H > 0) {
      const {X: x, Y: y, W: width, H: height} = row;
      text.boundingBox = service.pixelPolygon([[x, y], [x + width, y], [x + width, y + height], [x, y + height]],
                                               query.pixelWidth, query.pixelHeight);
    }
    texts.push(text);
  }
  if (!texts.length) throw Error("No text was detected.");
  finish({result: {texts}});
};

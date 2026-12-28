const service = require("./service");
const validDimension = value => Number.isFinite(value) && value > 0;

function normalizedPoints(vertices, width, height) {
  if (!Array.isArray(vertices) || vertices.length !== 4 ||
      !validDimension(width) || !validDimension(height)) return undefined;
  const points = [];
  for (const vertex of vertices) {
    if (!vertex || typeof vertex !== "object" || Array.isArray(vertex)) return undefined;
    // Cloud Vision omits zero-valued coordinates in its JSON response.
    const {x = 0, y = 0} = vertex;
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || x > width || y < 0 || y > height) return undefined;
    points.push({x: x / width, y: y / height});
  }
  if (new Set(points.map(({x, y}) => x + ":" + y)).size !== 4) return undefined;
  const [first, second, third, fourth] = points;
  const orientedArea = point => (second.x - first.x) * (point.y - first.y) - (second.y - first.y) * (point.x - first.x);
  return Math.max(Math.abs(orientedArea(third)), Math.abs(orientedArea(fourth))) > 1e-12 ? {points} : undefined;
}

function boxOf(node, width, height) {
  const box = node?.boundingBox;
  if (!box) return undefined;
  return normalizedPoints(box.normalizedVertices, 1, 1) ?? normalizedPoints(box.vertices, width, height);
}

function paragraphLines(paragraph, width, height) {
  if (!Array.isArray(paragraph?.words)) return undefined;
  const lines = [];
  let text = "";
  let bounds;
  let fullyPositioned = true;

  function flushLine() {
    if (text.trim()) {
      let boundingBox;
      if (fullyPositioned && bounds) {
        const {minX, minY, maxX, maxY} = bounds;
        boundingBox = {points: [{x: minX, y: minY}, {x: maxX, y: minY}, {x: minX, y: maxY}, {x: maxX, y: maxY}]};
      }
      lines.push({text: text.trim(), boundingBox});
    }
    text = "";
    bounds = undefined;
    fullyPositioned = true;
  }

  function applyBreak(type) {
    switch (type) {
      case "SPACE":
      case "SURE_SPACE":
        if (text && !text.endsWith(" ")) text += " ";
        break;
      case "EOL_SURE_SPACE":
      case "LINE_BREAK":
      case "HYPHEN":
        // A HYPHEN break does not add a hyphen to the recognized text.
        flushLine();
        break;
    }
  }

  function detectedBreak(node) {
    const value = node?.property?.detectedBreak;
    return value?.type && value.type !== "UNKNOWN" ? value : undefined;
  }

  function include(box) {
    if (!box) {
      fullyPositioned = false;
      return;
    }
    for (const {x, y} of box.points) {
      if (!bounds) bounds = {minX: x, maxX: x, minY: y, maxY: y};
      bounds.minX = Math.min(bounds.minX, x);
      bounds.minY = Math.min(bounds.minY, y);
      bounds.maxX = Math.max(bounds.maxX, x);
      bounds.maxY = Math.max(bounds.maxY, y);
    }
  }

  for (const word of paragraph.words) {
    if (!Array.isArray(word?.symbols) || !word.symbols.length) return undefined;
    const wordBox = boxOf(word, width, height);
    const wordBreak = detectedBreak(word);
    const firstBreak = detectedBreak(word.symbols[0]);
    if (wordBreak?.isPrefix && !firstBreak?.isPrefix) applyBreak(wordBreak.type);
    for (const symbol of word.symbols) {
      if (typeof symbol?.text !== "string" || !symbol.text) return undefined;
      const boundary = detectedBreak(symbol);
      if (boundary?.isPrefix) applyBreak(boundary.type);
      text += symbol.text;
      if (symbol.text.trim()) include(boxOf(symbol, width, height) ?? wordBox);
      if (boundary && !boundary.isPrefix) applyBreak(boundary.type);
    }
    const lastBreak = detectedBreak(word.symbols[word.symbols.length - 1]);
    if (wordBreak && !wordBreak.isPrefix && (!lastBreak || lastBreak.isPrefix)) applyBreak(wordBreak.type);
  }
  flushLine();
  return lines;
}

function recognizedRegions(annotation, query) {
  if (!Array.isArray(annotation?.pages)) return [];
  const regions = [];
  for (const page of annotation.pages) {
    if (!Array.isArray(page?.blocks)) continue;
    const width = validDimension(page.width) ? page.width : query.pixelWidth;
    const height = validDimension(page.height) ? page.height : query.pixelHeight;
    for (const block of page.blocks) {
      if (!Array.isArray(block?.paragraphs)) continue;
      const paragraphInfos = [];
      for (const paragraph of block.paragraphs) {
        const texts = paragraphLines(paragraph, width, height);
        if (!texts) return [];
        if (texts.length) paragraphInfos.push({texts, boundingBox: boxOf(paragraph, width, height)});
      }
      if (paragraphInfos.length) regions.push({paragraphInfos, boundingBox: boxOf(block, width, height)});
    }
  }
  return regions;
}

function hasCompleteText(plain, regions) {
  if (typeof plain !== "string" || !plain.trim()) return true;
  const withoutSpaces = text => text.normalize().replace(/\s/g, "");
  const reconstructed = regions.flatMap(region => region.paragraphInfos.flatMap(paragraph => paragraph.texts.map(line => line.text)));
  return withoutSpaces(reconstructed.join("")) === withoutSpaces(plain);
}

exports.supportLanguages = () => service.languages;
exports.supportBoundingBox = () => true;
exports.ocr = async function(query, finish) {
  const key = service.required("key", "a Google Cloud Vision API key");
  const response = await service.post("https://vision.googleapis.com/v1/images:annotate",
    {"X-Goog-Api-Key":key, "Content-Type":"application/json"},
    {requests:[{image:{content:query.image.toBase64()}, features:[{type:"DOCUMENT_TEXT_DETECTION"}]}]});
  const item = response.responses && response.responses[0];
  if (!item || item.error) throw Error("Cloud Vision could not recognize the image" + (item && item.error ? " (" + item.error.code + ")." : "."));
  const annotation = item.fullTextAnnotation;
  const text = annotation?.text;
  // Bob 1.20 added pixel dimensions alongside its structured OCR output.
  const supportsLayout = query.wantsOCRLayout === true ||
    (query.wantsOCRLayout === undefined && validDimension(query.pixelWidth) && validDimension(query.pixelHeight));
  if (supportsLayout) {
    const regionInfos = recognizedRegions(annotation, query);
    if (regionInfos.length && hasCompleteText(text, regionInfos)) {
      finish({result:{regionInfos}});
      return;
    }
  }
  if (typeof text !== "string" || !text.trim()) throw Error("No text was detected.");
  finish({result:{texts:text.split(/\r?\n/).filter(Boolean).map(text => ({text}))}});
};

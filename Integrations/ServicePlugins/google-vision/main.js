const service = require("./service");
exports.supportLanguages = () => service.languages;
exports.ocr = async function(query, finish) {
  const key = service.required("key", "a Google Cloud Vision API key");
  const response = await service.post("https://vision.googleapis.com/v1/images:annotate",
    {"X-Goog-Api-Key":key, "Content-Type":"application/json"},
    {requests:[{image:{content:query.image.toBase64()}, features:[{type:"DOCUMENT_TEXT_DETECTION"}]}]});
  const item = response.responses && response.responses[0];
  if (!item || item.error) throw Error("Cloud Vision could not recognize the image" + (item && item.error ? " (" + item.error.code + ")." : "."));
  const text = item.fullTextAnnotation && item.fullTextAnnotation.text;
  if (!text || !text.trim()) throw Error("No text was detected.");
  finish({result:{texts:text.split(/\r?\n/).filter(Boolean).map(text => ({text}))}});
};

"use strict";

const service = require("./service");
const prompt = require("./model-prompt");
const generation = require("./model-generation");
const thinking = require("./thinking");
const response = require("./model-response");

function parse(frame) {
  if (frame.candidates != null && !Array.isArray(frame.candidates)) throw Error(response.incomplete);
  const candidate = frame.candidates?.find(item => item && (item.index === 0 || item.index === undefined));
  const reason = candidate?.finishReason;
  if (reason === "MAX_TOKENS") throw Error("Gemini reached the output limit. Try a shorter passage.");
  if (frame.promptFeedback?.blockReason || ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].includes(reason)) {
    throw Error("The provider refused to translate this text.");
  }
  if (reason && !["STOP", "FINISH_REASON_UNSPECIFIED"].includes(reason)) throw Error(response.incomplete);
  const result = {text: "", reasoning: "", ended: reason === "STOP"};
  const parts = candidate?.content?.parts ?? [];
  if (!Array.isArray(parts)) throw Error(response.incomplete);
  for (const part of parts) {
    if (part?.functionCall) throw Error("The provider requested a tool instead of returning a translation.");
    if (typeof part?.text !== "string") continue;
    if (part.thought === true) result.reasoning += part.text;
    else if (part.thought === false || part.thought === undefined) result.text += part.text;
  }
  return result;
}

exports.supportLanguages = () => service.modelLanguages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "a Gemini API key");
  const model = service.required("model", "a Gemini model ID").replace(/^models\//, "");
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(model)) throw Error("Enter a valid Gemini model ID.");
  const method = response.streaming(query) ? "streamGenerateContent?alt=sse" : "generateContent";
  const {role, user} = prompt.resolve(query);
  const body = {contents: [{role: "user", parts: [{text: user}]}]};
  if (role) body.systemInstruction = {parts: [{text: role}]};
  const mode = thinking.mode(model);
  const generationConfig = generation.parameters(model);
  if (mode) {
    const thinkingConfig = mode === "disabled" ? {thinkingBudget: 0} :
      mode === "budget1024" ? {thinkingBudget: 1024, includeThoughts: true} :
      {thinkingLevel: mode.toUpperCase(), includeThoughts: true};
    generationConfig.thinkingConfig = thinkingConfig;
  }
  if (Object.keys(generationConfig).length) body.generationConfig = generationConfig;
  return response.translate(query, finish, {
    url: "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":" + method,
    header: {"x-goog-api-key": key, "Content-Type": "application/json"}, body
  }, parse);
};

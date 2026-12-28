"use strict";

const service = require("./service");
const prompt = require("./model-prompt");
const generation = require("./model-generation");
const thinking = require("./thinking");
const response = require("./model-response");

function checkStop(reason) {
  if (reason === "max_tokens") throw Error("Claude reached the output limit. Try a shorter passage.");
  if (reason === "refusal") throw Error("The provider refused to translate this text.");
  if (reason === "tool_use") throw Error("The provider requested a tool instead of returning a translation.");
  if (reason && !["end_turn", "stop_sequence"].includes(reason)) throw Error(response.incomplete);
}

function parseResponse() {
  let started = false;
  let block;
  let stopped = false;
  return (frame, stream) => {
    const result = {text: "", reasoning: ""};
    function append(part) {
      if (part?.type === "tool_use") throw Error("The provider requested a tool instead of returning a translation.");
      if (part?.type === "text" && typeof part.text === "string") result.text += part.text;
      if (part?.type === "thinking" && typeof part.thinking === "string") result.reasoning += part.thinking;
    }
    if (!stream) {
      checkStop(frame.stop_reason);
      if (!Array.isArray(frame.content)) throw Error(response.incomplete);
      for (const part of frame.content) append(part);
      return result;
    }
    switch (frame.type) {
      case "message_start":
        if (started) throw Error(response.invalid);
        started = true;
        break;
      case "content_block_start":
        if (!started || stopped || block || !Number.isInteger(frame.index) || !frame.content_block) throw Error(response.invalid);
        block = {index: frame.index, type: frame.content_block.type};
        append(frame.content_block);
        break;
      case "content_block_delta":
        if (!block || frame.index !== block.index || !frame.delta) throw Error(response.invalid);
        if (frame.delta.type === "text_delta") {
          if (block.type !== "text" || typeof frame.delta.text !== "string") throw Error(response.invalid);
          result.text = frame.delta.text;
        } else if (frame.delta.type === "thinking_delta") {
          if (block.type !== "thinking" || typeof frame.delta.thinking !== "string") throw Error(response.invalid);
          result.reasoning = frame.delta.thinking;
        }
        break;
      case "content_block_stop":
        if (!block || frame.index !== block.index) throw Error(response.invalid);
        block = undefined;
        break;
      case "message_delta":
        if (!started || block) throw Error(response.invalid);
        checkStop(frame.delta?.stop_reason);
        stopped ||= Boolean(frame.delta?.stop_reason);
        break;
      case "message_stop":
        if (!started || !stopped || block) throw Error(response.invalid);
        result.ended = true;
        break;
    }
    return result;
  };
}

exports.supportLanguages = () => service.modelLanguages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "an Anthropic API key");
  const model = service.required("model", "a Messages model ID");
  const {role, user} = prompt.resolve(query);
  const body = {model, max_tokens: 4096, messages: [{role: "user", content: user}]};
  if (role) body.system = role;
  if (response.streaming(query)) body.stream = true;
  const mode = thinking.mode(model);
  if (mode === "adaptive") body.thinking = {type: "adaptive", display: "summarized"};
  if (mode === "disabled") body.thinking = {type: "disabled"};
  if (mode === "budget1024") {
    body.thinking = {type: "enabled", budget_tokens: 1024};
    body.max_tokens += body.thinking.budget_tokens;
  }
  Object.assign(body, generation.parameters(model));
  return response.translate(query, finish, {
    url: "https://api.anthropic.com/v1/messages",
    header: {"x-api-key": key, "anthropic-version": "2023-06-01", "Content-Type": "application/json"}, body
  }, parseResponse());
};

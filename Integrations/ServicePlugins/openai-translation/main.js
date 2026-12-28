"use strict";

const prompt = require("./model-prompt");
const chat = require("./chat-completion");
const effortError = "Choose a reasoning effort supported by this model.";

function buildBody(query, model, streaming) {
  const config = $info.options.find(option => option.identifier === "reasoningEffort");
  const family = model.replace(/-[0-9]{4}-[0-9]{2}-[0-9]{2}$/, "");
  const groups = config.navewayMenuByModel;
  const menu = groups.find(group => group.models.includes(model)) ?? groups.find(group => group.models.includes(family));
  const effort = String($option.reasoningEffort ?? config.defaultValue).trim();
  const useDefault = effort === config.defaultValue;
  if (!useDefault && (!config.menuValues.some(choice => choice.value === effort) || (menu && !menu.values.includes(effort)))) {
    throw Error(effortError);
  }
  const body = prompt.chatBody(query, model, streaming, menu?.values.length > 0 ? "developer" : "system");
  if (!useDefault) body.reasoning_effort = effort;
  if (streaming) body.stream_options = {include_usage: true};
  return body;
}

function reviewFrame(frame) {
  const error = frame?.error;
  if (error?.param === "reasoning_effort" && error.type === "invalid_request_error") throw Error(effortError);
  if (["context_length_exceeded", "max_tokens_exceeded", "token_limit_exceeded"].includes(error?.code)) {
    throw Error("The provider reached a token limit before completing the translation.");
  }
  const tokens = frame?.usage?.completion_tokens_details?.reasoning_tokens;
  return Number.isInteger(tokens) && tokens > 0;
}

const provider = {
  endpoint: "https://api.openai.com/v1/chat/completions",
  keyLabel: "an OpenAI API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._:-]*$/,
  buildBody,
  reviewFrame
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);

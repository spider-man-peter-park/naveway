"use strict";

const service = require("./service");

const hasText = value => typeof value === "string" && value.trim() !== "";
const reasoningLimit = 65536;

function hasReasoning(message) {
  return hasText(message?.reasoning_content) || hasText(message?.reasoning) ||
    (Array.isArray(message?.reasoning_details) && message.reasoning_details.length > 0);
}

function reasoningText(message) {
  for (const value of [message?.reasoning_content, message?.reasoning]) {
    if (typeof value === "string" && value.length) return value;
  }
  if (!Array.isArray(message?.reasoning_details)) return "";
  return message.reasoning_details.map(detail => {
    const value = detail?.type === "reasoning.text" ? detail.text :
      detail?.type === "reasoning.summary" ? detail.summary : undefined;
    return typeof value === "string" ? value : "";
  }).join("");
}

function firstChoice(frame) {
  return Array.isArray(frame?.choices)
    ? frame.choices.find(choice => choice && (choice.index === 0 || choice.index === undefined))
    : undefined;
}

function checkCompletion(error, choice, message, status) {
  const failure = error ?? choice?.error;
  const type = failure?.metadata?.error_type;
  const reason = choice?.finish_reason;
  if (reason === "content_filter" || type === "content_policy_violation" || type === "refusal" || hasText(message?.refusal)) {
    throw Error("The provider refused to translate this text.");
  }
  if (reason === "length" || ["context_length_exceeded", "max_tokens_exceeded", "token_limit_exceeded"].includes(type)) {
    throw Error("The provider reached a token limit before completing the translation.");
  }
  if (reason === "tool_calls" || (Array.isArray(message?.tool_calls) && message.tool_calls.length)) {
    throw Error("The provider requested a tool instead of returning a translation.");
  }
  if (failure || (reason != null && reason !== "stop")) {
    const code = status ?? failure?.code;
    if (code !== undefined) checkStatus(code);
    throw Error("The provider did not complete the translation.");
  }
}

function checkStatus(status) {
  if (status === 401 || status === 403) {
    throw Error("The provider denied the request. Check the API key and model access.");
  }
  if (status === 429) throw Error("The provider rate-limited the request. Try again later.");
  if (!(status >= 200 && status < 300)) throw Error("The provider did not complete the translation.");
}

function finishedText(text, containsReasoning) {
  if (!hasText(text) && containsReasoning) throw Error("The provider returned reasoning without a translation.");
  return text;
}

async function complete(request, reviewFrame, showReasoning) {
  const response = await $http.request(request);
  const frame = response?.data;
  const choice = firstChoice(frame);
  const message = choice?.message;
  const status = response?.response?.statusCode;
  const additionalReasoning = reviewFrame?.(frame);
  checkCompletion(frame?.error, choice, message, status);
  checkStatus(status);
  if (choice?.finish_reason !== "stop") throw Error("The provider did not complete the translation.");
  return {text: finishedText(message?.content, hasReasoning(message) || additionalReasoning),
    reasoning: showReasoning ? reasoningText(message).slice(0, reasoningLimit) : ""};
}

async function stream(request, query, format, cumulative, reviewFrame, showReasoning) {
  const invalid = "The provider returned an invalid translation stream.";
  const object = value => value !== null && typeof value === "object" && !Array.isArray(value);
  let text = "";
  let reasoning = "";
  let containsReasoning = false;
  let stopped = false;
  let ended = false;
  const consume = service.sseMessages(message => {
    if (!message.trim()) return;
    if (message.trim() === "[DONE]") {
      ended = true;
      return;
    }
    if (ended) throw Error(invalid);
    let frame;
    try { frame = JSON.parse(message); }
    catch { throw Error(invalid); }
    if (!object(frame)) throw Error(invalid);
    const choice = firstChoice(frame);
    const delta = choice?.delta;
    checkCompletion(frame?.error, choice, delta);
    // Empty usage frames and role-only deltas are valid. A broken choice or a
    // content-bearing frame after stop must never turn a preview into a result.
    if (frame.choices != null && (!Array.isArray(frame.choices) || !frame.choices.every(object))) throw Error(invalid);
    if ((delta != null && !object(delta)) || (delta?.content != null && typeof delta.content !== "string") ||
        choice?.message != null || choice?.text != null ||
        (stopped && (delta?.content || hasReasoning(delta)))) throw Error(invalid);
    const additionalReasoning = reviewFrame?.(frame);
    containsReasoning ||= hasReasoning(delta) || additionalReasoning === true;
    if (!stopped) {
      const visibleText = typeof delta?.content === "string" ? delta.content : "";
      const thought = showReasoning && reasoning.length < reasoningLimit ? reasoningText(delta) : "";
      if (visibleText || thought) {
        if (visibleText) text = cumulative ? visibleText : text + visibleText;
        reasoning += thought.slice(0, reasoningLimit - reasoning.length);
        query.onStream({from: query.from, to: query.to, content: {format, text},
          thinkInfo: reasoning ? {content: reasoning} : undefined});
      }
    }
    // Usage frames may repeat the successful finish reason without supplying any content.
    stopped ||= choice?.finish_reason === "stop";
  });
  const response = await $http.streamRequest({
    ...request, header: {...request.header, Accept: "text/event-stream"}, cancelSignal: query.cancelSignal, streamHandler: consume
  });
  checkStatus(response?.response?.statusCode);
  if (!stopped || !ended) throw Error("The provider ended the translation stream before completion.");
  return {text: finishedText(text, containsReasoning), reasoning};
}

async function translate({endpoint, keyLabel, modelPattern, buildBody, format = "markdown", cumulativeModel,
                          apiKey, resolveModel, reviewFrame, showReasoning = true}, query, finish) {
  const key = apiKey ? apiKey() : service.required("key", keyLabel);
  const requestedModel = service.required("model", "a model ID");
  if (requestedModel.length > 128 || !modelPattern.test(requestedModel)) throw Error("Enter a valid model ID for the selected provider.");
  const model = resolveModel ? await resolveModel(requestedModel, query.cancelSignal) : requestedModel;
  const streaming = $option.responseMode === "stream" &&
    typeof $http.streamRequest === "function" && typeof query.onStream === "function";
  const request = {
    method: "POST", url: endpoint, timeout: 30, cancelSignal: query.cancelSignal,
    header: key ? {"Authorization": "Bearer " + key, "Content-Type": "application/json"} : {"Content-Type": "application/json"},
    body: buildBody ? buildBody(query, model, streaming) : {
      model, stream: streaming,
      messages: [{role: "system", content: service.translationInstruction(query)}, {role: "user", content: query.text}]
    }
  };
  const {text, reasoning} = streaming
    ? await stream(request, query, format, model === cumulativeModel, reviewFrame, showReasoning)
    : await complete(request, reviewFrame, showReasoning);
  service.translated(envelope => {
    if (hasText(reasoning)) envelope.result.thinkInfo = {content: reasoning};
    finish(envelope);
  }, text, query.from, query.to, format);
}

module.exports = {translate, supportLanguages: () => service.modelLanguages};

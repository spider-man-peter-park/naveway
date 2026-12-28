"use strict";

function parameters(model) {
  const profile = $info.navewayGeneration;
  const limit = String($option.maxOutputTokens || "").trim();
  const temperature = String($option.temperature || "").trim();
  const result = {};
  if (limit) {
    const value = Number(limit);
    if (!/^[0-9]+$/.test(limit) || value < 1 || value > 1048576) {
      throw Error("Enter a whole number of output tokens from 1 to 1,048,576.");
    }
    if (profile === "claude" && $option.thinkingMode === "budget1024" && value <= 1024) {
      throw Error("The output limit must exceed the 1,024-token thinking budget.");
    }
    const completion = ["openAI", "completion", "kimi", "grok"].includes(profile);
    const key = profile === "gemini" ? "maxOutputTokens" : completion ? "max_completion_tokens" : "max_tokens";
    result[key] = value;
  }
  if (!temperature) return result;
  const value = Number(temperature);
  if (!/^(?:[0-9]+(?:\.[0-9]{1,6})?|\.[0-9]{1,6})$/.test(temperature) || value > 2) {
    throw Error("Enter a temperature from 0 to 2 with up to six decimal places.");
  }
  if ((profile === "claude" || profile === "glm") && value > 1) {
    throw Error("This service accepts temperature values from 0 to 1.");
  }
  if (profile === "qwen" && value === 2) throw Error("Qwen temperature must be below 2.");
  const family = model.replace(/-[0-9]{4}-[0-9]{2}-[0-9]{2}$/, "");
  if (profile === "openAI") {
    const effort = $info.options.find(option => option.identifier === "reasoningEffort");
    const group = effort.navewayMenuByModel.find(item => item.models.includes(family));
    if (group?.values.length && !group.values.includes("none")) {
      throw Error("Leave Temperature blank for this model.");
    }
    const selection = $option.reasoningEffort ?? effort.defaultValue;
    if ((group?.values.length || selection !== effort.defaultValue) && selection !== "none") {
      throw Error("Set Reasoning Effort to Off or clear Temperature.");
    }
  }
  if (profile === "kimi" || (profile === "claude" && /^claude-(?:opus|sonnet|haiku)-(?:4-(?:[7-9]|[1-9][0-9]+)|[5-9])(?:-|$)/.test(family))) {
    throw Error("Leave Temperature blank for this model.");
  }
  if ((profile === "deepSeek" && $option.thinkingMode === "enabled") ||
      (profile === "claude" && ["adaptive", "budget1024"].includes($option.thinkingMode))) {
    throw Error("Clear Temperature or turn off thinking.");
  }
  result.temperature = value;
  return result;
}

module.exports = {parameters};

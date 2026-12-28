"use strict";

const prompt = require("./model-prompt");
const modeError = "Choose a thinking mode supported by this model.";

function mode(model) {
  const config = $info.options.find(option => option.identifier === "thinkingMode");
  const selection = $option.thinkingMode ?? config.defaultValue;
  if (selection === config.defaultValue) return undefined;
  const family = model.replace(/-[0-9]{4}-[0-9]{2}-[0-9]{2}$/, "");
  const groups = config.navewayMenuByModel;
  const menu = groups.find(group => group.models.includes(model)) ?? groups.find(group => group.models.includes(family));
  if (!config.menuValues.some(choice => choice.value === selection) || (menu && !menu.values.includes(selection))) {
    throw Error(modeError);
  }
  return selection;
}

function chatBody(field, streamOnly = []) {
  return (query, model, stream) => {
    const selection = mode(model);
    if (selection === "enabled" && !stream && streamOnly.includes(model)) {
      throw Error("Choose Stream Response to enable thinking with this model.");
    }
    const body = prompt.chatBody(query, model, stream);
    if (selection !== undefined) {
      body[field] = field === "thinking" ? {type: selection} : selection === "enabled";
    }
    return body;
  };
}

function reviewFrame(frame) {
  if (["enable_thinking", "thinking", "thinking.type"].includes(frame?.error?.param)) throw Error(modeError);
}

module.exports = {mode, chatBody, reviewFrame};

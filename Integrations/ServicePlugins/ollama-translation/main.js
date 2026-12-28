"use strict";

const service = require("./service");
const local = require("./local-model");
const chat = require("./chat-completion");
const thinking = require("./thinking");
const prompt = require("./model-prompt");

function cloudName(model) {
  const leaf = model.split("/").pop().toLowerCase();
  return /(?:^|:)cloud$|-cloud(?::|$)/.test(leaf);
}

async function installedModel(base, name, cancelSignal) {
  const latest = name.split("/").pop().includes(":") ? name : name + ":latest";
  const response = await local.listModels(base + "/api/tags", "", cancelSignal);
  if (!Array.isArray(response?.models)) throw Error("Ollama returned an invalid model list.");
  const match = response.models.find(model => model?.name === name || model?.name === latest);
  if (!match) throw Error("Install the selected Ollama model before translating.");
  if (match.remote_host || match.remote_model || cloudName(match.name)) {
    throw Error("Choose an installed Ollama model that runs on this Mac.");
  }
  return match.name;
}

async function checkThinking(base, name, mode, cancelSignal) {
  if (mode === undefined) return;
  const response = await $http.request({
    method: "POST", url: base + "/api/show", timeout: 10, cancelSignal,
    header: {"Content-Type": "application/json"}, body: {model: name}
  });
  const checkError = "The local Ollama server could not check this model's thinking options. Try the provider default or check the server version.";
  if (response?.response?.statusCode !== 200 || !response.data || typeof response.data !== "object" || Array.isArray(response.data)) {
    throw Error(checkError);
  }
  const info = response.data;
  if (info.remote_host || info.remote_model) throw Error("Choose an installed Ollama model that runs on this Mac.");
  // Older Ollama servers may report the capability without enumerating its settings.
  if (info.thinking == null) {
    if (Array.isArray(info.capabilities) && info.capabilities.includes("thinking")) return;
    throw Error(checkError);
  }
  const values = info.thinking.values;
  const choice = mode === "enabled" ? true : mode === "disabled" ? false : mode;
  if (!Array.isArray(values) || !values.includes(choice)) throw Error("Choose a thinking mode supported by this model.");
}

async function resolve(base, name, mode, signal) {
  const installed = await installedModel(base, name, signal);
  await checkThinking(base, installed, mode, signal);
  return installed;
}

exports.supportLanguages = local.supportLanguages;
exports.pluginValidate = async function(finish) {
  const model = service.required("model", "a model ID");
  await resolve(local.baseURL(11434), model, thinking.mode(model));
  finish({result: true});
};
exports.translate = async (query, finish) => {
  const base = local.baseURL(11434);
  const mode = thinking.mode(service.required("model", "a model ID"));
  if (mode === undefined) {
    return local.translate(base, query, finish, () => "", (model, signal) => installedModel(base, model, signal));
  }
  const effort = mode === "enabled" ? "medium" : mode === "disabled" ? "none" : mode;
  try {
    await chat.translate({
      endpoint: base + "/v1/chat/completions", apiKey: () => "", modelPattern: /^[^\u0000-\u001f\u007f]+$/,
      resolveModel: (model, signal) => resolve(base, model, mode, signal),
      buildBody: (item, model, stream) => ({
        ...prompt.chatBody(item, model, stream), reasoning_effort: effort
      })
    }, query, finish);
  } catch (error) {
    if (error?.code === -1004) throw Error("Start the local model server and check its port in the service settings.");
    throw error;
  }
};

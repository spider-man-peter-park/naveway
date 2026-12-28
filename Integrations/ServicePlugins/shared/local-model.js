"use strict";

const chat = require("./chat-completion");

function baseURL(defaultPort) {
  const input = String($option.port || "").trim() || String(defaultPort);
  const port = Number(input);
  if (!/^\d+$/.test(input) || !Number.isInteger(port) || port < 1 || port > 65535) {
    throw Error("Enter a local server port from 1 to 65535.");
  }
  return "http://127.0.0.1:" + port;
}

async function reachServer(operation) {
  try { return await operation(); }
  catch (error) {
    if (error?.code === -1004) throw Error("Start the local model server and check its port in the service settings.");
    throw error;
  }
}

async function listModels(url, token, cancelSignal) {
  const response = await reachServer(() => $http.request({method: "GET", url, timeout: 10, cancelSignal,
    header: token ? {"Authorization": "Bearer " + token} : {}}));
  const status = response?.response?.statusCode;
  if (status === 401 || status === 403) throw Error("The local model server rejected the API token.");
  if (!(status >= 200 && status < 300)) throw Error("The local model server could not list its models.");
  return response.data;
}

function translate(base, query, finish, apiKey, resolveModel) {
  return reachServer(() => chat.translate({endpoint: base + "/v1/chat/completions", apiKey, resolveModel,
    buildBody: require("./model-prompt").chatBody,
    modelPattern: /^[^\u0000-\u001f\u007f]+$/}, query, finish));
}

module.exports = {baseURL, listModels, translate, supportLanguages: chat.supportLanguages};

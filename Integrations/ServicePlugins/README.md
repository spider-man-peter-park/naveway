# Naveway service plugins

In the packaged app, open Service Plugins and choose **Add a Service**. Select a provider, install it, enter its account credentials and allow the displayed HTTPS host. Enable the service and save. Translation, image recognition and speech share the same installed services.

| Service | Input sent when invoked | Account instructions |
| --- | --- | --- |
| Google Cloud Translation | Text and language pair | [Cloud Translation Basic](https://docs.cloud.google.com/translate/docs/reference/rest/v2/translate) |
| Microsoft Translator | Text and language pair | [Azure Translator](https://learn.microsoft.com/en-us/azure/ai-services/translator/text-translation/reference/v3/translate) |
| Baidu Translate | Text and language pair | [Baidu general translation API](https://api.fanyi.baidu.com/product/113) |
| Youdao Translate | Text and language pair | [Youdao text translation API](https://ai.youdao.com/DOCSIRMA/html/trans/api/wbfy/index.html) |
| OpenAI | Text, language pair and your chosen model | [OpenAI API](https://platform.openai.com/docs/api-reference/chat/create) |
| Anthropic Claude | Text, language pair and your chosen model | [Anthropic Claude API](https://platform.claude.com/docs/en/api/messages/create) |
| Google Gemini | Text, language pair and your chosen model | [Google Gemini API](https://ai.google.dev/api/generate-content) |
| Google Cloud Vision | The selected image | [Google Cloud OCR](https://cloud.google.com/vision/docs/ocr) |
| Google Cloud Text-to-Speech | Text and language | [Google Cloud Text-to-Speech](https://cloud.google.com/text-to-speech/docs/reference/rest/v1/text/synthesize) |

The sources in each folder are original Naveway adapters. Run `python3 scripts/package-service-plugins.py /path/to/output` to produce independently installable ZIP archives. The two signed translation APIs include [crypto-js 4.2.0](https://www.npmjs.com/package/crypto-js/v/4.2.0), distributed with its MIT license. The npm archive was verified with its published SHA-512 integrity value.

For model-based translation, enter an API key and a model ID enabled on that account. The response opens in the Markdown viewer. Requests go to the named provider when you invoke the service. Account billing follows the provider’s plan.

For external packages, see the [Bob plugin host API and compatibility limits](../../docs/BOB-PLUGIN-API.md).

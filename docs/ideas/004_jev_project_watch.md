---
title: "Open-weight and hosted System One decision models as ranking candidates"
doc_type: "idea"
lifecycle: "concept"
status: "source_intake"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-11-29"
summary: "A survey of decision models that speak the System One API, hosted through OpenRouter or downloadable with open weights, and a proposed local-plus-remote comparison set sized for a 16 GB Apple Silicon machine."
origin: "conversation"
claims: "unchecked"
claims_as_of: "2026-11-28"
related: ["docs/plans/015_optional_jev_ranking_projection.md", "docs/adr/013_optional_jev_ranking_projection.md", "docs/ideas/003_graph_decision_model.md"]
conflicts: "Routing Jev or other models through OpenRouter contradicts Plan 015's scope (no hosted gateway, proxy, or third-party relay for Jev), and its four-model set exceeds Stage 4C's frozen set of at most three local models."
promote_when: "Plan 015 Stage 4C picks its local models: each candidate named here then has its weights, license, size, and System One compatibility checked at the source and recorded in the Plan 015 log."
body_language: "ru"
---

# Jev Project Watch

## User prompt

> а это что у хаггин фейс? [https://openrouter.ai/models?output_modalities=decisions](https://openrouter.ai/models?output_modalities=decisions)

---

## User prompt

> или опенроутер

---

## Assistant response

Да, это **OpenRouter**, не Hugging Face.

И для нашей темы страница очень важная: OpenRouter фактически уже выделил **`Decisions` как отдельную modality**, рядом с `Text / Image / Embeddings / Rerank`. То есть Jev-подобные модели начинают оформляться в отдельный класс моделей, а не как единичный эксперимент TypeSafe. [OpenRouter](https://openrouter.ai/models?output_modalities=decisions)

Сейчас через OpenRouter видны, среди прочих:

- **TypeSafe Jev 1.13** — оригинальный System One / decision model. OpenRouter предоставляет для него специальный Decisions API. [OpenRouter](https://openrouter.ai/blog/insights/what-is-jev/?utm_source=chatgpt.com)
- **Perplexity Decider V1 27B** — вышел 1 октября 2026; `state → noul / choice / score`, до 128 вопросов за один запрос, 262K context. [OpenRouter](https://openrouter.ai/perplexity/pplx-decider-v1-27b)
- **Liquid AI D1** — тот же System One-контракт `choice / score / yes-no`, 66K context. [OpenRouter](https://openrouter.ai/models?output_modalities=decisions)
- **Cloudflare Clef 27B** и **Clef Flash 9B** — открытые decision-модели Cloudflare; возвращают вероятности вариантов непосредственно, без генерации текста. [OpenRouter](https://openrouter.ai/cloudflare/clef-flash) +1
- **Inception Mercury Decide** — ещё одна настоящая decision model; заявлено до 14 decisions/sec и тот же `/v1/systemone` schema, что у Jev. Сейчас на OpenRouter она даже доступна бесплатно. [OpenRouter](https://openrouter.ai/models?output_modalities=decisions)
- **Together Tev1 4B Experimental** — немного другой зверь: обучен принимать решения, но внутри сохраняет обычный next-token LM head и возвращает label через chat API. Поэтому это скорее хороший baseline для сравнения с «настоящими» non-generative models. [OpenRouter](https://openrouter.ai/models?output_modalities=decisions)

То есть OpenRouter сейчас делает примерно вот это:

```
                  OpenRouter Decisions API
                         /v1/systemone
                              │
          ┌────────────┬──────┼──────┬────────────┐
          │            │      │      │            │
         Jev        Decider    D1    Clef       Mercury
       TypeSafe    Perplexity Liquid Cloudflare Inception
```

### И это очень хорошо для твоей архитектуры

Фактически **OpenRouter уже сделал внешний model-agnostic слой**, который мы с тобой собирались делать внутри semidx.

Твой слой может стать совсем тонким:

```
semidx
   ↓
DecisionEngine
   ↓
OpenRouterProvider
   ↓
model =
    typesafe/jev-1.13
    perplexity/pplx-decider-v1-27b
    liquid/d1
    cloudflare/clef
    cloudflare/clef-flash
    inception/mercury-decide
```

И дальше:

```
один DecisionRequest
        ↓
     fan-out
   ↙    ↓    ↘
 Jev  Decider  D1 ...
   ↘    ↓    ↙
ComparisonResult
```

То есть для **первой фазы semidx тебе, возможно, вообще не нужен отдельный provider для каждой модели**.

Достаточно:

```
DecisionProvider
    ├── OpenRouterProvider
    ├── TypeSafeDirectProvider   // контроль
    └── LocalProvider            // Ollaya/свои модели
```

А внутри `OpenRouterProvider` модель — просто параметр.

И ещё важный момент: **OpenRouter не является владельцем этих моделей**. Это агрегатор/inference gateway, примерно как единая API-точка доступа к моделям разных компаний. Hugging Face больше ориентирован на **хранение весов, datasets, model cards и локальное/hosted inference**, тогда как OpenRouter здесь играет роль **унифицированного runtime/API-router**.

Для твоего эксперимента OpenRouter сейчас почти идеален: **одним API-key можно shadow-run сразу несколько совершенно разных decision architectures на одном и том же corpus semidx**. Это сильно упрощает тот comparative harness, который мы проектировали.

---

## User prompt

> смотри есть ли модели которые можно скачать с открытыми весами?

---

## Assistant response

Да. Причём уже есть несколько **реально скачиваемых decision-моделей с открытыми весами**, а не только API.

Из того, что мы обсуждали через OpenRouter, я подтвердил такие:

| Модель | Веса | Архитектура | Для нас |
| --- | --- | --- | --- |
| **Perplexity Decider V1 27B** | ✅ полные, **52.2 GB**, Apache-2.0 | Qwen3.5 + специальный readout | ⭐ Очень интересно |
| **Cloudflare Clef Flash 9B** | ✅ полные, **19.1 GB**, Apache-2.0 | Qwen3.5-9B + joint decision head | ⭐⭐⭐ |
| **Cloudflare Clef 27B** | ✅ полные, Apache-2.0 | 27B + joint decision head, multimodal | ⭐⭐, но тяжёлая |
| **Together Tev1 4B** | ✅ полные, **9.34 GB** | обычный LM-head, генерирует label | хороший baseline |
| **Together Tev1 0.8B** | ✅ полные | тот же принцип | дешёвый baseline |
### 1. Perplexity Decider V1 27B

Это особенно приятная находка: **Perplexity действительно выложила полную модель**, а не только API.

Официальный Hugging Face содержит 11 `safetensors` shards, `readout.safetensors`, inference-код и `decision_config.json`. Общий размер репозитория — **52.2 GB**, лицензия Apache 2.0. [Hugging Face](https://huggingface.co/perplexity-ai/pplx-decider-v1-27b/tree/main)

[Perplexity pplx-decider-v1-27b на Hugging Face](https://huggingface.co/perplexity-ai/pplx-decider-v1-27b?utm_source=chatgpt.com)

То есть:

```
state
question(s)
options
   ↓
Qwen3.5 27B
   ↓
special readout
   ↓
probabilities
```

Это настоящий кандидат для твоего `LocalDecisionProvider`.

---

### 2. Cloudflare Clef Flash 9B

Вот эту я бы обязательно скачал для экспериментов.

**19.1 GB**, Apache 2.0, официальные weights Cloudflare. Backbone — Qwen3.5-9B, сверху **joint schema head**, который одновременно оценивает варианты всех вопросов; свободный текст для decision-path не генерируется. [Hugging Face](https://huggingface.co/Cloudflare/clef-flash/tree/main) +1

[Cloudflare Clef Flash — Hugging Face](https://huggingface.co/Cloudflare/clef-flash?utm_source=chatgpt.com)

Причём модель умеет:

```
text
JSON
image
video
   ↓
typed questions
   ↓
probability / option
```

И Cloudflare прямо заявляет совместимость с **Jev/SystemOne API**. [Hugging Face](https://huggingface.co/Cloudflare/clef-flash/blame/main/README.md?utm_source=chatgpt.com)

Для semidx vision тебе не нужен, но архитектура интересная.

---

### 3. Cloudflare Clef 27B

То же семейство, но 27B.

Веса тоже лежат официально на Hugging Face в `safetensors`, Apache 2.0. [Hugging Face](https://huggingface.co/Cloudflare/clef/blob/main/model-00011-of-00012.safetensors?utm_source=chatgpt.com) +1

[Cloudflare Clef 27B](https://huggingface.co/Cloudflare/clef?utm_source=chatgpt.com)

Для первоначальной локальной разработки я бы её **не брал** — слишком тяжёлая, когда Clef Flash позволяет проверить практически ту же архитектурную гипотезу.

---

## А вот ещё интереснее: модели вне OpenRouter

Тут выбор даже лучше.

### 4. Kev — целое семейство

Есть:

```
Kev-0.8B
Kev-4B
Kev-9B
Kev-27B
```

И это уже **настоящие decision models с pointer head**, а не LLM, которой говорят «ответь A/B/C».

Архитектура:

```
Qwen backbone
     ↓
prefill only
     ↓
pointer head
     ↓
P(option 1)
P(option 2)
...
```

Свободный текст не генерируется.

И главное — реализован **TypeSafe `/v1/systemone`**. [Hugging Face](https://huggingface.co/jaredpalmer/kev-0.8b/blob/main/README.md?utm_source=chatgpt.com) +2

#### Kev-0.8B

Самый интересный для разработки.

Он работает:

> на laptop или **4 GB GPU**

и построен на Qwen3.5-0.8B. [Hugging Face](https://huggingface.co/jaredpalmer/kev-0.8b/blob/main/README.md?utm_source=chatgpt.com)

[Kev-0.8B](https://huggingface.co/jaredpalmer/kev-0.8b?utm_source=chatgpt.com)

То есть можно буквально:

```
твой существующий Jev adapter
        ↓
http://localhost:8009/v1/systemone
        ↓
Kev
```

и приложение вообще не должно знать, что это не Jev.

Это **идеально для твоего model-agnostic теста**.

---

### 5. Kev-4B

Уже серьёзнее по качеству.

Авторы указывают, что модель помещается на:

- один 24 GB GPU;
- **32 GB Apple Silicon Mac**. [Hugging Face](https://huggingface.co/jaredpalmer/kev-4b/blob/main/README.md?utm_source=chatgpt.com)

[Kev-4B](https://huggingface.co/jaredpalmer/kev-4b?utm_source=chatgpt.com)

Для твоего Mac это может быть особенно интересный вариант, если памяти достаточно.

---

### 6. Strands Decider 2B

Ещё один хороший вариант.

Официальный checkpoint:

```
Qwen3.5-2B-Base
       +
LoRA
       +
decision readout head
```

Код, training recipe, dataset inventory и evals опубликованы под Apache 2.0. Запуск официально поддерживает:

````
CUDA
MPS     ← Mac
CPU
``` :chatgpt-content-reference{index="12"}

[Strands Decider 2B](https://huggingface.co/StrandsAgents/strands-decider-2B-hobson-v19?utm_source=chatgpt.com)

**Вот эту я бы тоже обязательно положил в benchmark.**

---

### 7. Winnow

Есть интересные:

```text
Winnow-E4B
Winnow-12B
````

Winnow-E4B — Gemma 4 fine-tune; есть скачиваемые GGUF, decision API `/v1/systemone`, при этом модель сохраняет возможность обычного chat inference. [Hugging Face](https://huggingface.co/EldanRing/Winnow-E4B?local-app=lemonade&utm_source=chatgpt.com)

[Winnow-E4B](https://huggingface.co/EldanRing/Winnow-E4B?utm_source=chatgpt.com)

---

### 8. Jeff 1

Тоже open-weight, но я бы поставил ниже.

Это:

```
Qwen3-4B
   +
LoRA
```

а решение получается из **token probabilities** LM-head, а не специализированной pointer/decision head. Код и adapter Apache 2.0. [GitHub](https://github.com/Gestalt-Lab/jeff?utm_source=chatgpt.com) +1

То есть полезный baseline, но архитектурно менее интересный для semidx.

---

## И есть Together Tev1

Очень любопытный контрольный эксперимент.

Есть полностью скачиваемые:

```
Tev1-0.8B
Tev1-4B
```

Tev1-4B весит **9.34 GB**. Together выложила также полный training recipe и код. [Hugging Face](https://huggingface.co/collections/togethercomputer/tev1?utm_source=chatgpt.com) +1

Но это **не настоящий System-One runtime**.

Они сами подчёркивают:

> модель сохраняет стандартный next-token LM head.

Она получает:

```
state
question
options A/B/C
```

и **генерирует один токен `A`/`B`/`C`**. [Hugging Face](https://huggingface.co/togethercomputer/Tev1-4B-experimental?hardware=v100-16gb&utm_source=chatgpt.com)

Именно поэтому она прекрасна как контроль:

```
настоящая decision head
             VS
обычный LLM, обученный выдавать label
```

---

## А что из OpenRouter пока НЕ удалось подтвердить как open-weight

Для этих я нашёл API, но **не нашёл официально опубликованных скачиваемых весов**:

```
TypeSafe Jev        ❌
Liquid D1           ❌
Inception Mercury   ❌
```

Это не значит, что они никогда их не выпустят — только что **на сегодня я не вижу подтверждённых официальных downloadable weights**.

OpenRouter сейчас показывает Jev-подобный рынок как минимум из Decider, D1, Clef/Clef Flash, Mercury и других моделей. [OpenRouter](https://openrouter.ai/models?output_modalities=decisions) +1

---

## Для нашего semidx я бы взял 4 модели

Не двадцать.

```
                        DecisionEngine
                              │
         ┌────────────────────┼───────────────────┐
         │                    │                   │
       Jev API           LOCAL MODELS         CONTROL
                              │                   │
                    ┌─────────┼─────────┐         │
                    ▼         ▼         ▼         ▼
                 Kev-0.8B  Strands-2B Clef-9B  Tev1-4B
```

Почему именно так:

**Kev-0.8B** — дешёвая настоящая pointer-head model.

 **Strands 2B** — более серьёзная специализированная model.

 **Clef Flash 9B** — модель крупного игрока и другая decision-head architecture.

 **Tev1 4B** — контроль: насколько вообще специализированная архитектура выигрывает у обычного fine-tuned LLM.

А потом рядом настоящий:

**Jev hosted**.

И всё это прогнать **одними и теми же `CALL_TARGET / SYMBOL_MATCH / EDGE_EXISTENCE` примерами**.

Вот тогда у нас получится уже очень содержательный эксперимент: не «какая модель победила в чужом benchmark», а **нужна ли вообще специализированная System-One архитектура для разрешения ambiguity в code graph**.

---

## User prompt

> у меня 16 и силикон 4

---

## Assistant response

Тогда у тебя **Mac на Apple Silicon M4 с 16 GB unified memory** — и это меняет выбор.

**Kev-4B я бы не ставил первым кандидатом.** Для него комфортнее 32 GB. На 16 GB он может запускаться только в сильно квантованном виде и с ограничениями по context, но для стабильных сравнений это уже не лучший baseline.

Для твоей машины я бы начал так:

- **Kev-0.8B** — лучший первый кандидат, должен работать нормально локально.
- **Strands Decider 2B** — тоже очень интересен; на 16 GB M4 должен быть реалистичным вариантом, особенно в 4/8-bit.
- **Tev1-0.8B** — хороший контрольный baseline.
- **Tev1-4B / Kev-4B** — только после квантования и если захочется проверить качество против скорости.
- **Clef Flash 9B / Decider 27B** — для 16 GB уже не локальный практичный вариант; их лучше гонять через OpenRouter/API или на внешнем GPU.

То есть твой локальный стенд я бы сделал таким:

```
Mac M4 / 16 GB
     │
     ├── Kev 0.8B
     ├── Strands Decider 2B
     └── Tev1 0.8B
            │
            ▼
      DecisionProvider

Remote
     │
     ├── Jev
     ├── Clef Flash
     ├── Perplexity Decider
     └── другие OpenRouter Decisions
```

Это даже удобно: **локальные маленькие модели + remote сильные модели идут через один и тот же `DecisionEngine`**, а ты сравниваешь качество/latency/cost на одном corpus.

Для первого практического эксперимента я бы выбрал **Kev-0.8B + твой Jev adapter**. Это даст самый чистый A/B: **локальная open-weight pointer model против оригинального Jev**.
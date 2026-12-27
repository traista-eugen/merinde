// The AI gateway: every AI edge function calls a provider through
// callAi. Usage and rules: docs/ai-models.md#gateway.

export {
  type AiCall,
  type AiDeps,
  type AiInputPart,
  type AiResult,
  type AiTask,
  callAi,
  type ImageType,
  PRIMARY_BUDGET_MS,
  type ReasoningEffort,
} from "./client.ts";
export { AiError, type AiErrorCode, errorResponse } from "./errors.ts";
export {
  CATALOGUE,
  defaultModel,
  isListedModel,
  isProvider,
  type Provider,
  PROVIDERS,
  TASK_GROUPS,
  type TaskGroup,
} from "./models.ts";
export type { Target } from "./targets.ts";
export { type JsonSchema, schemaProblems, validate } from "./schema.ts";
export {
  type AiUsageRow,
  supabaseUsageSink,
  USAGE_TIMEOUT_MS,
  type UsageSink,
} from "./usage.ts";

import { ApiConfig } from '../model/Lab';

export const STEP_PLAN_BASE: string = 'https://api.stepfun.com/step_plan/v1';
export const STEP_PLAN_MODEL: string = 'step-3.5-flash';

export function isStepPlan(endpoint: string): boolean {
  return /^https:\/\/api\.stepfun\.(com|ai)\/step_plan\/v1(?:\/chat\/completions)?\/?$/i.test(endpoint.trim());
}

export function normalizeApiConfig(config: ApiConfig): ApiConfig {
  let endpoint = config.endpoint.trim();
  const step = isStepPlan(endpoint);
  const protocol = step ? 'openai' : config.protocol;
  if (protocol === 'openai')
    endpoint = endpoint.replace(/\/+$/, '');
  if (protocol === 'openai' && /\/v\d+$/i.test(endpoint))
    endpoint += '/chat/completions';
  return {
    endpoint: endpoint,
    model: config.model.trim() || (step ? STEP_PLAN_MODEL : ''),
    protocol: protocol
  };
}

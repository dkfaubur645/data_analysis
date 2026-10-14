export interface LabField {
  id: string;
  name: string;
  unit: string;
  kind: string;
  required: boolean;
}
export interface Formula {
  id: string;
  name: string;
  expression: string;
  unit: string;
}
export interface Template {
  name: string;
  fields: LabField[];
  formulas: Formula[];
}
export interface Batch {
  id: string;
  name: string;
  note: string;
  startedAt: number;
  schema: Template;
  demo: boolean;
}
export interface FieldValue {
  fieldId: string;
  value: string;
}
export interface LabRecord {
  id: string;
  batchId: string;
  sampledAt: number;
  savedAt: number;
  values: FieldValue[];
  source: string;
  original: string;
}
export interface QueryFilter {
  range: string;
  metricId: string;
  chartType: string;
}
export interface Calculation {
  value: number | null;
  error: string;
}
export interface Statistics {
  count: number;
  average: number | null;
  min: number | null;
  max: number | null;
}
export interface ChartPoint {
  time: number;
  value: number | null;
  label: string;
}
export interface CategoryCount {
  name: string;
  count: number;
}
export interface ApiConfig {
  endpoint: string;
  model: string;
  protocol: string;
}
export interface RecordDraft {
  values: FieldValue[];
  sampledAt: number | null;
  warnings: string[];
}
export function makeId(prefix: string): string {
  return `${prefix}_${Date.now()}_${Math.floor(Math.random() * 1000000)}`;
}
export function emptyTemplate(): Template {
  return {
    name: '光电协同实验',
    fields: [],
    formulas: []
  };
}

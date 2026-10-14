import { Batch, Calculation, CategoryCount, FieldValue, LabRecord, QueryFilter, Statistics, Template } from './Lab';

export function valueOf(values: FieldValue[], id: string): string {
  const item = values.find((value: FieldValue) => value.fieldId === id);
  return item ? item.value : '';
}

export function numeric(text: string): number | null {
  const input = text.trim();
  if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(input))
    return null;
  const result = Number(input);
  return Number.isFinite(result) ? result : null;
}

// Only arithmetic, whitelisted Math functions and {fieldId} references are accepted. No eval.
class ArithmeticParser {
  private position: number = 0;
  private tokens: string[] = [];
  private values: FieldValue[];
  private schema: Template;
  private validateOnly: boolean;
  constructor(expression: string, values: FieldValue[], schema: Template, validateOnly: boolean) {
    this.values = values;
    this.schema = schema;
    this.validateOnly = validateOnly;
    const compact = expression.trim();
    if (compact.length === 0 || compact.length > 500)
      throw new Error('公式长度需为1—500字符');
    this.tokens = compact.match(/\s+|\{[A-Za-z_][A-Za-z0-9_]*\}|(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?|[A-Za-z_][A-Za-z0-9_]*|[(),+\-*/%^]/g) || [];
    if (this.tokens.join('') !== compact)
      throw new Error('公式包含不支持的字符，请使用英文符号和函数名');
    this.tokens = this.tokens.filter((token) => token.trim().length > 0);
  }

  parse(): number {
    const result = this.expression();
    if (this.position !== this.tokens.length)
      throw new Error('公式存在多余字符或缺少运算符');
    if (!this.validateOnly && !Number.isFinite(result))
      throw new Error('计算结果不是有限数值');
    return result;
  }

  private expression(): number {
    let result = this.term();
    while (this.peek() === '+' || this.peek() === '-') {
      const op = this.tokens[this.position++];
      const next = this.term();
      result = this.finite(op === '+' ? result + next : result - next);
    }
    return result;
  }

  private finite(value: number): number {
    if (!this.validateOnly && !Number.isFinite(value))
      throw new Error('计算结果不是有限数值');
    return this.validateOnly ? 1 : value;
  }

  private term(): number {
    let result = this.factor();
    while (this.peek() === '*' || this.peek() === '/' || this.peek() === '%') {
      const op = this.tokens[this.position++];
      const next = this.factor();
      if ((op === '/' || op === '%') && next === 0 && !this.validateOnly)
        throw new Error(op === '/' ? '除数为零' : '取余的除数为零');
      result = this.finite(op === '*' ? result * next : op === '/' ? result / next : result % next);
    }
    return result;
  }

  private factor(): number {
    if (this.peek() === '+' || this.peek() === '-') {
      const sign = this.tokens[this.position++];
      return (sign === '-' ? -1 : 1) * this.factor();
    }
    return this.power();
  }

  private power(): number {
    const base = this.primary();
    if (this.peek() !== '^')
      return base;
    this.position++;
    const exponent = this.factor();
    if (!this.validateOnly && base === 0 && exponent < 0)
      throw new Error('零不能取负数次幂');
    if (!this.validateOnly && base < 0 && !Number.isInteger(exponent))
      throw new Error('负数底数不支持非整数次幂');
    return this.finite(Math.pow(base, exponent));
  }

  private primary(): number {
    const token = this.tokens[this.position++];
    if (!token)
      throw new Error('公式不完整');
    if (token === '(') {
      const result = this.expression();
      if (this.tokens[this.position++] !== ')')
        throw new Error('括号不匹配');
      return result;
    }
    if (token.startsWith('{')) {
      const id = token.slice(1, -1);
      const field = this.schema.fields.find((item) => item.id === id);
      if (!field || field.kind !== 'number')
        throw new Error('引用了不存在的数值字段');
      if (this.validateOnly)
        return 1;
      const result = numeric(valueOf(this.values, id));
      if (result === null)
        throw new Error(`缺少有效数值：${field.name}`);
      return result;
    }
    if (token === 'pi' || token === 'e')
      return token === 'pi' ? Math.PI : Math.E;
    if (/^[A-Za-z_]/.test(token))
      return this.functionValue(token);
    const result = numeric(token);
    if (result === null)
      throw new Error('公式中出现非法位置的运算符');
    return result;
  }

  private functionValue(name: string): number {
    const unary = ['sqrt', 'abs', 'ln', 'log10', 'exp', 'floor', 'ceil'];
    if (!unary.includes(name) && !['min', 'max', 'round'].includes(name))
      throw new Error(`不支持的函数：${name}`);
    if (this.tokens[this.position++] !== '(')
      throw new Error(`${name} 后需填写括号`);
    const args: number[] = [];
    if (this.peek() !== ')') {
      args.push(this.expression());
      while (this.peek() === ',') {
        this.position++;
        args.push(this.expression());
      }
    }
    if (this.tokens[this.position++] !== ')')
      throw new Error(`${name} 的括号不匹配`);
    if (unary.includes(name) && args.length !== 1)
      throw new Error(`${name} 需要 1 个参数`);
    if ((name === 'min' || name === 'max') && args.length < 2)
      throw new Error(`${name} 至少需要 2 个参数`);
    if (name === 'round' && args.length !== 1 && args.length !== 2)
      throw new Error('round 需要 1 或 2 个参数');
    // Saving validates grammar and references; domains depend on actual record values.
    if (this.validateOnly)
      return 1;
    const value = args[0];
    if (name === 'sqrt' && value < 0)
      throw new Error('开根号的输入不能为负数');
    if ((name === 'ln' || name === 'log10') && value <= 0)
      throw new Error('对数的输入必须大于零');
    switch (name) {
      case 'sqrt':
        return this.finite(Math.sqrt(value));
      case 'abs':
        return Math.abs(value);
      case 'ln':
        return this.finite(Math.log(value));
      case 'log10':
        return this.finite(Math.log10(value));
      case 'exp':
        return this.finite(Math.exp(value));
      case 'floor':
        return Math.floor(value);
      case 'ceil':
        return Math.ceil(value);
      case 'min':
        return Math.min(...args);
      case 'max':
        return Math.max(...args);
      default: {
        const digits = args.length === 2 ? args[1] : 0;
        if (!Number.isInteger(digits) || digits < 0 || digits > 12)
          throw new Error('round 的小数位数必须为 0—12 的整数');
        // toFixed rounds the represented value, with ties away from zero.
        return this.finite(Number(value.toFixed(digits)));
      }
    }
  }

  private peek(): string {
    return this.tokens[this.position] || '';
  }
}

export function calculate(expression: string, values: FieldValue[], schema: Template,
  validateOnly: boolean = false): Calculation {
  try {
    const result = new ArithmeticParser(expression, values, schema, validateOnly).parse();
    return {
      value: validateOnly ? null : result,
      error: ''
    };
  } catch (error) {
    return {
      value: null,
      error: (error as Error).message
    };
  }
}

export function validateTemplate(schema: Template): string {
  if (!schema.name.trim())
    return '请填写实验名称';
  if (schema.fields.length === 0)
    return '请至少添加一个记录字段';
  const names: string[] = [];
  const ids: string[] = [];
  for (const field of schema.fields) {
    if (!field.name.trim())
      return '字段名称不能为空';
    if (names.includes(field.name.trim()) || ids.includes(field.id))
      return '字段名称和编号不能重复';
    names.push(field.name.trim());
    ids.push(field.id);
  }
  for (const formula of schema.formulas) {
    if (!formula.name.trim())
      return '公式名称不能为空';
    if (names.includes(formula.name.trim()) || ids.includes(formula.id))
      return '指标名称和编号不能重复';
    names.push(formula.name.trim());
    ids.push(formula.id);
    const result = calculate(formula.expression, [], schema, true);
    if (result.error)
      return `${formula.name}：${result.error}`;
  }
  return '';
}

export function validateRecord(record: LabRecord, schema: Template): string {
  if (!Number.isFinite(record.sampledAt) || record.sampledAt <= 0)
    return '采样时间无效';
  for (const field of schema.fields) {
    const text = valueOf(record.values, field.id)
      .trim();
    if (!text && field.required)
      return `请填写${field.name}`;
    if (text && field.kind === 'number' && numeric(text) === null)
      return `${field.name}需要有效数值`;
  }
  return '';
}

export function filterRecords(records: LabRecord[], batchId: string, filter: QueryFilter,
  now: number = Date.now()): LabRecord[] {
  let result = records.filter((record) => record.batchId === batchId)
    .sort((left, right) => right.sampledAt - left.sampledAt || right.savedAt - left.savedAt || right.id.localeCompare(left.id));
  if (filter.range === '3d' || filter.range === '7d') {
    const start = now - (filter.range === '3d' ? 3 : 7) * 86400000;
    result = result.filter((record) => record.sampledAt >= start && record.sampledAt <= now);
  }
  if (filter.range === '20' || filter.range === '100')
    result = result.slice(0, Number(filter.range));
  return result;
}

export function metric(record: LabRecord, batch: Batch, id: string): Calculation {
  const formula = batch.schema.formulas.find((item) => item.id === id);
  if (formula)
    return calculate(formula.expression, record.values, batch.schema);
  const value = numeric(valueOf(record.values, id));
  return {
    value: value,
    error: value === null ? '缺少有效数值' : ''
  };
}

export function statistics(records: LabRecord[], batch: Batch, id: string): Statistics {
  const values: number[] = [];
  records.forEach((record) => {
    const result = metric(record, batch, id);
    if (result.value !== null)
      values.push(result.value);
  });
  if (values.length === 0)
    return {
      count: 0,
      average: null,
      min: null,
      max: null
    };
  return {
    count: values.length,
    average: values.reduce((sum, value) => sum + value, 0) / values.length,
    min: Math.min(...values),
    max: Math.max(...values)
  };
}

export function categories(records: LabRecord[], id: string): CategoryCount[] {
  const result: CategoryCount[] = [];
  records.forEach((record) => {
    const value = valueOf(record.values, id)
      .trim();
    if (!value)
      return;
    const found = result.find((item) => item.name === value);
    if (found)
      found.count++; else
      result.push({
        name: value,
        count: 1
      });
  });
  return result;
}

export function displayNumber(value: number | null): string {
  return value === null ? '—' : `${Number(value.toPrecision(7))}`;
}

export function localTime(time: number): string {
  const date = new Date(time);
  const pad = (value: number): string => `${value}`.padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

export function parseLocalTime(text: string): number | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?$/.exec(text.trim());
  if (!match)
    return null;
  const date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]), Number(match[4]), Number(match[5]), Number(match[6] || '0'));
  if (date.getFullYear() !== Number(match[1]) || date.getMonth() + 1 !== Number(match[2]) ||
    date.getDate() !== Number(match[3]) || date.getHours() !== Number(match[4]) ||
    date.getMinutes() !== Number(match[5]) || date.getSeconds() !== Number(match[6] || '0'))
    return null;
  return date.getTime();
}

// Executes the production .ets logic with TypeScript transpilation. Platform APIs are explicit mocks.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.LAB_TYPESCRIPT_PATH || 'D:/Program Files/Huawei/DevEco Studio/tools/ohpm/node_modules/typescript');
const root = path.resolve(__dirname, '../entry/src/main/ets');
const cache = new Map();
let checks = 0;
let response = {
  responseCode: 200,
  result: ''
};
let requestCount = 0;
let destroyed = 0;
let lastOptions;
let lastUrl;
let delay = null;
const tables = {
  template: new Map(),
  batches: new Map(),
  records: new Map(),
  camera_events: new Map()
};
const settings = new Map();
const assets = new Map();
let failAssetWrite = false;
let failAssetRead = false;
let assetReadDelay = null;
let transaction = null;
let failRecordInsert = false;
let failDeleteTable = '';
const photoFiles = new Set();
const removedPhotos = [];
class Predicates {
  constructor(table) {
    this.table = table;
    this.filters = [];
    this.order = '';
  }

  equalTo(column, value) {
    this.filters.push([column, value]);
    return this;
  }

  orderByDesc(column) {
    this.order = column;
    return this;
  }
}
function matches(row, predicate) {
  return predicate.filters.every(([column, value]) => row[column] === value);
}
const db = {
  executeSql: async () => { },
  insert: async (table, row, conflict) => {
    if (table === 'records' && failRecordInsert)
      throw new Error('SIMULATED_STORAGE_FAILURE');
    if (!conflict && tables[table].has(row.id))
      throw new Error('duplicate primary key');
    if (conflict === 2 && tables[table].has(row.id))
      return -1;
    tables[table].set(row.id, {
      ...row
    });
    return 1;
  },
  update: async (row, predicate) => {
    let count = 0;
    for (const [id, old] of tables[predicate.table])
      if (matches(old, predicate)) {
        tables[predicate.table].set(id, {
          ...row
        });
        count++;
      }
    return count;
  },
  delete: async predicate => {
    if (predicate.table === failDeleteTable)
      throw new Error('SIMULATED_DELETE_FAILURE');
    let count = 0;
    for (const [id, row] of tables[predicate.table])
      if (matches(row, predicate)) {
        tables[predicate.table].delete(id);
        count++;
      }
    return count;
  },
  query: async predicate => {
    const rows = [...tables[predicate.table].values()].filter(row => matches(row, predicate));
    if (predicate.order)
      rows.sort((a, b) => b[predicate.order] - a[predicate.order]);
    let index = -1;
    return {
      goToNextRow: () => ++index < rows.length,
      getColumnIndex: () => 0,
      getString: () => rows[index].payload,
      close: () => { }
    };
  },
  beginTransaction: () => {
    transaction = Object.fromEntries(Object.entries(tables)
      .map(([name, rows]) => [name, new Map(rows)]));
  },
  commit: () => {
    transaction = null;
  },
  rollBack: () => {
    for (const name of Object.keys(tables))
      tables[name] = transaction[name];
    transaction = null;
  }
};
const network = {
  http: {
    RequestMethod: {
      POST: 'POST'
    },
    HttpDataType: {
      STRING: 0
    },
    createHttp: () => ({
      request: async (url, options) => {
        requestCount++;
        lastUrl = url;
        lastOptions = options;
        if (delay)
          await delay;
        return response;
      },
      destroy: () => {
        destroyed++;
      }
    })
  }
};
let permission = 0;
let listener;
let capturer;
let releases = 0;
let sessions = [];
let stopped = 0;
let engineCreates = 0;
const engine = {
  setListener: value => {
    listener = value;
  },
  startListening: params => {
    sessions.push(params.sessionId);
  },
  writeAudio: () => { },
  finish: id => {
    listener.onResult(id, {
      result: '当前读数42',
      isLast: true
    });
    listener.onComplete(id);
  },
  cancel: () => { },
  shutdown: () => { }
};
const mocks = {
  '@kit.ArkTS': {
    util: {
      TextEncoder: class {
        encodeInto(value) {
          return Uint8Array.from(Buffer.from(value, 'utf8'));
        }
      },
      TextDecoder: {
        create: () => ({
          decodeToString: value => Buffer.from(value)
            .toString('utf8')
        })
      }
    }
  },
  '@kit.AssetStoreKit': {
    asset: {
      Tag: {
        ALIAS: 1,
        SECRET: 2,
        RETURN_TYPE: 3,
        ACCESSIBILITY: 4,
        CONFLICT_RESOLUTION: 5
      },
      ReturnType: {
        ALL: 0
      },
      Accessibility: {
        DEVICE_POWERED_ON: 0
      },
      ConflictResolution: {
        OVERWRITE: 0
      },
      ErrorCode: {
        NOT_FOUND: 24000002
      },
      query: async attributes => {
        if (assetReadDelay)
          await assetReadDelay;
        if (failAssetRead)
          throw {
            code: 24000001
          };
        const alias = Buffer.from(attributes.get(1))
          .toString('utf8');
        if (!assets.has(alias))
          throw {
            code: 24000002
          };
        return [new Map([[2, assets.get(alias)]])];
      },
      add: async attributes => {
        if (failAssetWrite)
          throw {
            code: 24000008
          };
        assets.set(Buffer.from(attributes.get(1))
          .toString('utf8'), attributes.get(2));
      },
      remove: async attributes => {
        if (failAssetWrite)
          throw {
            code: 24000008
          };
        const alias = Buffer.from(attributes.get(1))
          .toString('utf8');
        if (!assets.delete(alias))
          throw {
            code: 24000002
          };
      }
    }
  },
  '@kit.ArkData': {
    relationalStore: {
      SecurityLevel: {
        S1: 1
      },
      ConflictResolution: {
        ON_CONFLICT_REPLACE: 1,
        ON_CONFLICT_IGNORE: 2
      },
      RdbPredicates: Predicates,
      getRdbStore: async () => db
    },
    preferences: {
      getPreferences: async () => ({
        get: async (key, fallback) => settings.has(key) ? settings.get(key) : fallback,
        put: async (key, value) => settings.set(key, value),
        flush: async () => { }
      })
    }
  },
  '@kit.NetworkKit': network,
  '@kit.CameraKit': {
    camera: {
      CameraPosition: {
        CAMERA_POSITION_BACK: 1
      },
      CameraFormat: {
        CAMERA_FORMAT_JPEG: 2000
      },
      SceneMode: {
        NORMAL_PHOTO: 1
      },
      getCameraManager: () => ({
        getSupportedCameras: () => [{
          cameraPosition: 1
        }],
        getSupportedOutputCapability: () => ({
          photoProfiles: [],
          previewProfiles: []
        })
      })
    }
  },
  '@kit.ImageKit': {},
  '@kit.CoreFileKit': {
    fileIo: {
      accessSync: path => photoFiles.has(path),
      unlinkSync: path => {
        if (path.includes('locked'))
          throw new Error('simulated image lock');
        photoFiles.delete(path);
        removedPhotos.push(path);
      }
    }
  },
  '@kit.AbilityKit': {
    abilityAccessCtrl: {
      createAtManager: () => ({
        requestPermissionsFromUser: async () => ({
          authResults: [permission]
        })
      })
    }
  },
  '@kit.CoreSpeechKit': {
    speechRecognizer: {
      createEngine: async () => {
        engineCreates++;
        return engine;
      }
    }
  },
  '@kit.AudioKit': {
    audio: {
      AudioSamplingRate: {
        SAMPLE_RATE_16000: 16000
      },
      AudioChannel: {
        CHANNEL_1: 1
      },
      AudioSampleFormat: {
        SAMPLE_FORMAT_S16LE: 1
      },
      AudioEncodingType: {
        ENCODING_TYPE_RAW: 0
      },
      SourceType: {
        SOURCE_TYPE_MIC: 0
      },
      AudioState: {
        STATE_RUNNING: 2
      },
      createAudioCapturer: async () => {
        capturer = {
          state: 1,
          on: () => { },
          off: () => { },
          start: async () => {
            capturer.state = 2;
          },
          stop: async () => {
            stopped++;
            capturer.state = 1;
          },
          release: async () => {
            releases++;
          }
        };
        return capturer;
      }
    }
  }
};
function load(file) {
  const full = path.resolve(root, file.endsWith('.ets') ? file : file + '.ets');
  if (cache.has(full))
    return cache.get(full);
  const source = fs.readFileSync(full, 'utf8');
  const output = ts.transpileModule(source, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2021,
      module: ts.ModuleKind.CommonJS
    }
  }).outputText;
  const module = {
    exports: {}
  };
  cache.set(full, module.exports);
  const localRequire = name => name.startsWith('.') ? load(path.relative(root, path.resolve(path.dirname(full), name))) : mocks[name] || require(name);
  vm.runInThisContext('(function(require,module,exports){' + output + '\n})', {
    filename: full
  })(localRequire, module, module.exports);
  return module.exports;
}
function check(name, action) {
  action();
  checks++;
  console.log('PASS ' + name);
}
async function checkAsync(name, action) {
  await action();
  checks++;
  console.log('PASS ' + name);
}
const A = load('model/Analysis');
const AI = load('services/LabAI');
const schema = {
  name: '测试模板',
  fields: [
    {
      id: 'a',
      name: '起始值',
      kind: 'number',
      required: true,
      unit: 'u'
    },
    {
      id: 'b',
      name: '当前值',
      kind: 'number',
      required: false,
      unit: 'u'
    },
    {
      id: 'g',
      name: '组别',
      kind: 'category',
      required: false,
      unit: ''
    }
  ],
  formulas: [{
    id: 'ratio',
    name: '变化率',
    expression: '({a}-{b})/{a}*100',
    unit: '%'
  }]
};
const values = [{
  fieldId: 'a',
  value: '100'
}, {
  fieldId: 'b',
  value: '75'
}];
const batch = {
  id: 'batch',
  name: '测试批次',
  schema,
  demo: false,
  startedAt: 1,
  note: ''
};
function record(id, time, a = '100', b = '75', group = 'A') {
  return {
    id: String(id),
    batchId: 'batch',
    sampledAt: time,
    savedAt: time + 1,
    source: '测试',
    original: '',
    values: [{
      fieldId: 'a',
      value: a
    }, {
      fieldId: 'b',
      value: b
    }, {
      fieldId: 'g',
      value: group
    }]
  };
}
async function main() {
  check('formula precedence and parentheses', () => assert.equal(A.calculate('({a}-{b})/{a}*100', values, schema)
    .value, 25));
  check('unary operators and decimals', () => assert.equal(A.calculate('-(-.5 + 2)*3', [], schema)
    .value, -4.5));
  check('power binds before unary signs and associates to the right', () => {
    for (const [expression, expected] of [['-2^2', -4], ['(-2)^2', 4], ['2^3^2', 512], ['2^-2', .25], ['2*3^2+1', 19]])
      assert.equal(A.calculate(expression, [], schema)
        .value, expected);
  });
  check('remainder shares multiplication precedence and preserves dividend sign', () => {
    for (const [expression, expected] of [['10%3', 1], ['-10%3', -1], ['10%3*2+1', 3], ['10%(2+1)', 1]])
      assert.equal(A.calculate(expression, [], schema)
        .value, expected);
    assert.match(A.calculate('10%0', [], schema)
      .error, /取余.*零/);
  });
  check('scientific notation and mathematical constants in formulas', () => {
    assert.equal(A.calculate('1e-3+2E2', [], schema)
      .value, 200.001);
    assert.equal(A.calculate('pi*2', [], schema)
      .value, Math.PI * 2);
    assert.equal(A.calculate('ln(e)', [], schema)
      .value, 1);
  });
  check('nested functions accept expressions and raw field references', () => {
    assert.equal(A.calculate('sqrt(abs(-9))+max(1,2^3,min(9,10))', [], schema)
      .value, 12);
    assert.equal(A.calculate('sqrt({a}^2)+abs({b})', values, schema)
      .value, 175);
    assert.match(A.calculate('abs({g})', values, schema)
      .error, /数值字段/);
    assert.match(A.calculate('sqrt({b})', [], schema)
      .error, /缺少/);
  });
  check('logarithms, exponential and rounding functions', () => {
    for (const [expression, expected] of [['log10(100)', 2], ['exp(0)', 1], ['floor(-2.1)', -3], ['ceil(-2.1)', -2], ['round(3.14159,2)', 3.14], ['round(-2.5)', -3], ['round(2.5)', 3]])
      assert.equal(A.calculate(expression, [], schema)
        .value, expected);
    assert.ok(Math.abs(A.calculate('ln(exp(2))', [], schema).value - 2) < 1e-12);
  });
  check('function domains and invalid powers have explicit errors', () => {
    for (const expression of ['sqrt(-1)', 'ln(0)', 'log10(-1)', '0^-1', '(-2)^.5'])
      assert.ok(A.calculate(expression, [], schema)
        .error, expression);
  });
  check('whitelisted functions enforce argument counts and punctuation', () => {
    for (const expression of ['sqrt()', 'sqrt(1,2)', 'min()', 'max(1)', 'round()', 'round(1,2,3)', 'abs(1,)', 'min(,2)', 'sqrt 9', 'sqrt(9', 'min(1 2)', 'PI', 'sum(1,2)', 'constructor(1)', 'sqrt(9);1'])
      assert.ok(A.calculate(expression, [], schema)
        .error, expression);
  });
  check('round precision is an integer in the documented range', () => {
    for (const expression of ['round(1,-1)', 'round(1,13)', 'round(1,1.5)'])
      assert.match(A.calculate(expression, [], schema)
        .error, /小数位数/);
    assert.equal(A.calculate('round(1.23456789,12)', [], schema)
      .value, 1.23456789);
  });
  check('overflow is rejected even when subsequent operations would hide it', () => {
    for (const expression of ['1/(10^400)', '1/exp(1000)', '0*(1e308*1e308)', '1/(1e308+1e308)'])
      assert.match(A.calculate(expression, [], schema)
        .error, /有限数值/);
  });
  check('syntax-only validation allows data-dependent function domains', () => {
    for (const expression of ['sqrt({a}-{b})', 'ln({a}-{b})', '({a}-{b})^-1', '1%({a}-{b})'])
      assert.equal(A.calculate(expression, [], schema, true)
        .error, '');
    assert.ok(A.calculate('sqrt({missing})', [], schema, true)
      .error);
    assert.ok(A.calculate('min({a})', [], schema, true)
      .error);
  });
  check('division by zero is an error, not zero', () => assert.match(A.calculate('1/0', [], schema)
    .error, /零/));
  check('missing field is an error', () => assert.match(A.calculate('{b}', [], schema)
    .error, /缺少/));
  check('category and formula references rejected', () => {
    assert.ok(A.calculate('{g}', values, schema, true)
      .error);
    assert.ok(A.calculate('{ratio}', values, schema, true)
      .error);
  });
  check('no arbitrary expressions accepted', () => ['alert(1)', '1;2', 'Math.random()', '2**3', '1 2', '(1', '2+', '', ')1(']
    .forEach(expression => assert.ok(A.calculate(expression, values, schema, true)
      .error, expression)));
  check('syntax validation does not reject data-dependent division', () => assert.equal(A.calculate('1/({a}-{b})', [], schema, true)
    .error, ''));
  check('nonfinite results rejected', () => assert.ok(A.calculate('99999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999999', [], schema)
    .error));
  check('numeric parsing rejects units, blank, hex, Infinity', () => ['1mg', '', '0x10', 'Infinity', 'NaN', '1e999'].forEach(value => assert.equal(A.numeric(value), null)));
  check('numeric parsing accepts negative and scientific notation', () => assert.equal(A.numeric(' -1.2e2 '), -120));
  check('required and invalid record values blocked', () => {
    assert.match(A.validateRecord(record('1', 1, ''), schema), /起始值/);
    assert.match(A.validateRecord(record('1', 1, 'abc'), schema), /有效数值/);
    assert.match(A.validateRecord(record('1', NaN), schema), /时间/);
    assert.equal(A.validateRecord(record('1', 1), schema), '');
  });
  check('template duplicate names and invalid formulas rejected', () => {
    assert.equal(A.validateTemplate(schema), '');
    assert.ok(A.validateTemplate({
      ...schema,
      fields: [...schema.fields, {
        ...schema.fields[0],
        id: 'c'
      }]
    }));
    assert.ok(A.validateTemplate({
      ...schema,
      formulas: [{
        ...schema.formulas[0],
        expression: '{missing}'
      }]
    }));
  });
  check('strict local date and leap-day handling', () => {
    assert.equal(A.parseLocalTime('2026-02-29 12:00:00'), null);
    assert.equal(A.parseLocalTime('2026-10-13 25:00:00'), null);
    assert.equal(A.localTime(A.parseLocalTime('2024-02-29 12:34:56')), '2024-02-29 12:34:56');
  });
  const now = Date.parse('2026-10-13T12:00:00+08:00');
  const records = Array.from({
    length: 125
  }, (_, i) => record(i, now - i * 3600000));
  records.push({
    ...record('other', now),
    batchId: 'other'
  }, record('future', now + 1));
  check('latest 20 and 100 select by sampling time', () => {
    const latest = A.filterRecords(records, 'batch', {
      range: '20'
    }, now);
    assert.equal(latest.length, 20);
    assert.equal(latest[0].id, 'future');
    assert.equal(A.filterRecords(records, 'batch', {
      range: '100'
    }, now)
      .length, 100);
  });
  check('3-day cutoff inclusive, future excluded', () => assert.equal(A.filterRecords(records, 'batch', {
    range: '3d'
  }, now)
    .length, 73));
  check('7-day cutoff and batch isolation', () => assert.equal(A.filterRecords(records, 'batch', {
    range: '7d'
  }, now)
    .length, 125));
  check('invalid values omitted from statistics', () => {
    const result = A.statistics([record(1, 1), record(2, 2, '100', '50'), record(3, 3, '', '')], batch, 'ratio');
    assert.deepEqual(result, {
      count: 2,
      average: 37.5,
      min: 25,
      max: 50
    });
    assert.equal(A.statistics([], batch, 'ratio')
      .average, null);
  });
  check('category counts skip empty entries', () => assert.deepEqual(A.categories([record(1, 1), record(2, 2), record(3, 3, '1', '2', '')], 'g'), [{
    name: 'A',
    count: 2
  }]));
  check('model draft never silently invents missing required values', () => {
    const draft = AI.recordDraft(JSON.stringify({
      values: [{
        fieldId: 'b',
        value: '42'
      }],
      sampledAt: null,
      warnings: []
    }), schema);
    assert.equal(A.valueOf(draft.values, 'a'), '');
    assert.ok(draft.warnings.some(text => text.includes('起始值')));
  });
  check('unknown fields and unit-bearing numbers remain unresolved', () => {
    const draft = AI.recordDraft(JSON.stringify({
      values: [{
        fieldId: 'a',
        value: '1mg'
      }, {
        fieldId: 'unknown',
        value: '3'
      }],
      sampledAt: null,
      warnings: []
    }), schema);
    assert.equal(draft.values.length, 0);
    assert.ok(draft.warnings.length >= 3);
  });
  check('malformed model data and duplicate fields rejected', () => {
    for (const input of ['null', '{}', '[]', '{"values":[null],"warnings":[],"sampledAt":null}'])
      assert.throws(() => AI.recordDraft(input, schema));
    assert.throws(() => AI.recordDraft(JSON.stringify({
      values: [values[0], values[0]],
      sampledAt: null,
      warnings: []
    }), schema));
  });
  check('explicit model time validated, ambiguous time preserved for confirmation', () => {
    assert.equal(AI.recordDraft(JSON.stringify({
      values,
      sampledAt: '昨天',
      warnings: []
    }), schema)
      .sampledAt, null);
    assert.equal(A.localTime(AI.recordDraft(JSON.stringify({
      values,
      sampledAt: '2026-10-13 10:00:00',
      warnings: []
    }), schema)
      .sampledAt), '2026-10-13 10:00:00');
  });
  check('query accepts only allowed ranges and compatible metrics', () => {
    assert.equal(AI.queryDraft('{"range":"20","metricId":"ratio","chartType":"line"}', schema)
      .range, '20');
    assert.equal(AI.queryDraft('{"range":"all","metricId":"g","chartType":"pie"}', schema)
      .metricId, 'g');
    for (const input of ['null', '{}', '{"range":"30d","metricId":"a","chartType":"line"}', '{"range":"20","metricId":"a","chartType":"pie"}', '{"range":"20","metricId":"g","chartType":"line"}'])
      assert.throws(() => AI.queryDraft(input, schema));
    assert.throws(() => AI.queryDraft('{"error":"不支持跨批次查询"}', schema), /跨批次/);
  });
  await checkAsync('unconfigured API does not issue a network request', async () => {
    const before = requestCount;
    await assert.rejects(new AI.LabAI({
      endpoint: '',
      model: '',
      protocol: 'structured'
    }, '').parseQuery('查询', schema), /尚未配置/);
    assert.equal(requestCount, before);
  });
  await checkAsync('structured request and response run through production adapter', async () => {
    response = {
      responseCode: 200,
      result: '{"range":"20","metricId":"a","chartType":"line"}'
    };
    const result = await new AI.LabAI({
      endpoint: 'https://example.invalid/parse',
      model: '',
      protocol: 'structured'
    }, 'TEST_ONLY').parseQuery('最近20条', schema);
    assert.equal(result.range, '20');
    assert.equal(JSON.parse(lastOptions.extraData)
      .operation, 'parseQuery');
    assert.equal(lastOptions.header.Authorization, 'Bearer TEST_ONLY');
    assert.ok(destroyed > 0);
  });
  await checkAsync('HTTP failure and malformed JSON never produce data', async () => {
    const client = new AI.LabAI({
      endpoint: 'https://example.invalid/parse',
      model: '',
      protocol: 'structured'
    }, '');
    response = {
      responseCode: 401,
      result: ''
    };
    await assert.rejects(client.parseRecord('读数1', schema), /401/);
    response = {
      responseCode: 200,
      result: 'not json'
    };
    await assert.rejects(client.parseRecord('读数1', schema));
  });
  await checkAsync('compatibility mode uses explicit model and parses fenced JSON', async () => {
    response = {
      responseCode: 200,
      result: JSON.stringify({
        choices: [{
          message: {
            content: '```json\n{"range":"20","metricId":"a","chartType":"line"}\n```'
          }
        }]
      })
    };
    const client = new AI.LabAI({
      endpoint: 'https://example.invalid/chat',
      model: 'TEST_MODEL',
      protocol: 'openai'
    }, '');
    assert.equal((await client.parseQuery('查询', schema)).range, '20');
    assert.equal(JSON.parse(lastOptions.extraData)
      .model, 'TEST_MODEL');
  });
  await checkAsync('overlapping requests rejected', async () => {
    let unblock;
    delay = new Promise(resolve => {
      unblock = resolve;
    });
    response = {
      responseCode: 200,
      result: '{"range":"20","metricId":"a","chartType":"line"}'
    };
    const client = new AI.LabAI({
      endpoint: 'https://example.invalid/parse',
      model: '',
      protocol: 'structured'
    }, '');
    const first = client.parseQuery('查询', schema);
    await assert.rejects(client.parseQuery('查询', schema), /正在请求/);
    unblock();
    await first;
    delay = null;
  });
  await checkAsync('cancelled API response cannot become a draft', async () => {
    let unblock;
    delay = new Promise(resolve => {
      unblock = resolve;
    });
    response = {
      responseCode: 200,
      result: '{"range":"20","metricId":"a","chartType":"line"}'
    };
    const client = new AI.LabAI({
      endpoint: 'https://example.invalid/parse',
      model: '',
      protocol: 'structured'
    }, '');
    const pending = client.parseQuery('查询', schema);
    const rejected = assert.rejects(pending, /取消/);
    client.cancel();
    unblock();
    await rejected;
    delay = null;
  });
  const Endpoint = load('services/ApiEndpoint');
  check('Step Plan base URL resolves to chat endpoint and compatibility protocol', () => {
    assert.deepEqual(Endpoint.normalizeApiConfig({
      endpoint: ' https://api.stepfun.com/step_plan/v1/ ',
      protocol: 'structured',
      model: ''
    }), {
      endpoint: 'https://api.stepfun.com/step_plan/v1/chat/completions',
      protocol: 'openai',
      model: 'step-3.5-flash'
    });
  });
  check('full endpoint is not appended twice and custom model is preserved', () => {
    const config = {
      endpoint: 'https://api.stepfun.com/step_plan/v1/chat/completions',
      protocol: 'openai',
      model: 'my-model'
    };
    assert.deepEqual(Endpoint.normalizeApiConfig(config), config);
  });
  check('only compatible base addresses are expanded', () => {
    assert.equal(Endpoint.normalizeApiConfig({
      endpoint: 'https://example.invalid/v1/',
      protocol: 'openai',
      model: 'm'
    })
      .endpoint, 'https://example.invalid/v1/chat/completions');
    assert.equal(Endpoint.normalizeApiConfig({
      endpoint: 'https://example.invalid/custom/',
      protocol: 'structured',
      model: ''
    })
      .endpoint, 'https://example.invalid/custom/');
    assert.equal(Endpoint.isStepPlan('https://api.stepfun.com.evil.invalid/step_plan/v1'), false);
  });
  await checkAsync('Step Plan adapter sends correct URL, model and Bearer header', async () => {
    response = {
      responseCode: 200,
      result: JSON.stringify({
        choices: [{
          message: {
            content: '{"range":"20","metricId":"a","chartType":"line"}'
          }
        }]
      })
    };
    const client = new AI.LabAI({
      endpoint: 'https://api.stepfun.com/step_plan/v1',
      protocol: 'structured',
      model: ''
    }, 'TEST_ONLY');
    assert.equal((await client.parseQuery('最近20条', schema)).range, '20');
    assert.equal(lastUrl, 'https://api.stepfun.com/step_plan/v1/chat/completions');
    assert.equal(JSON.parse(lastOptions.extraData)
      .model, 'step-3.5-flash');
    assert.equal(lastOptions.header.Authorization, 'Bearer TEST_ONLY');
  });
  await checkAsync('Step Plan missing key and 401 produce clear errors', async () => {
    const config = {
      endpoint: 'https://api.stepfun.com/step_plan/v1',
      protocol: 'structured',
      model: ''
    };
    const before = requestCount;
    await assert.rejects(new AI.LabAI(config, '').parseQuery('查询', schema), /请填写阶跃星辰 API Key/);
    assert.equal(requestCount, before);
    response = {
      responseCode: 401,
      result: ''
    };
    await assert.rejects(new AI.LabAI(config, 'TEST_ONLY').parseQuery('查询', schema), /API Key无效/);
  });
  const C = load('model/ColorMonitor');
  check('camera region averages RGBA pixels and excludes transparent pixels', () => {
    const pixels = new Uint8Array([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 0]);
    assert.deepEqual(C.averageColor(pixels, 2, 2, {
      x: 0,
      y: 0,
      width: 1,
      height: 1
    }), {
      red: 85,
      green: 85,
      blue: 85
    });
    assert.deepEqual(C.averageColor(pixels, 2, 2, {
      x: 0.5,
      y: 0,
      width: 0.5,
      height: 0.5
    }), {
      red: 0,
      green: 255,
      blue: 0
    });
    assert.throws(() => C.averageColor(pixels, 2, 2, {
      x: 0.9,
      y: 0,
      width: 0.5,
      height: 1
    }), /区域/);
    assert.throws(() => C.averageColor(pixels.slice(1), 2, 2, {
      x: 0,
      y: 0,
      width: 1,
      height: 1
    }), /图像/);
  });
  check('camera normalized RGB distance and detector options', () => {
    assert.equal(C.colorDifference({
      red: 0,
      green: 0,
      blue: 0
    }, {
      red: 255,
      green: 255,
      blue: 255
    }), 100);
    assert.throws(() => new C.ColorDetector({
      red: 0,
      green: 0,
      blue: 0
    }, 0, 3));
    assert.throws(() => new C.ColorDetector({
      red: 0,
      green: 0,
      blue: 0
    }, 10, 1));
  });
  check('camera records first sustained sample time and triggers only once', () => {
    const base = {
      red: 100,
      green: 100,
      blue: 100
    };
    const changed = {
      red: 180,
      green: 100,
      blue: 100
    };
    const detector = new C.ColorDetector(base, 10, 3);
    assert.equal(detector.push(changed, 1000, 2000), null);
    assert.equal(detector.push(changed, 3000, 2000), null);
    const event = detector.push(changed, 5000, 2000);
    assert.equal(event.sampledAt, 1000);
    assert.equal(event.detectedAt, 5000);
    assert.equal(detector.push(changed, 7000, 2000), null);
  });
  check('camera ignores transient changes and resets after capture gaps', () => {
    const base = {
      red: 100,
      green: 100,
      blue: 100
    };
    const changed = {
      red: 180,
      green: 100,
      blue: 100
    };
    const detector = new C.ColorDetector(base, 10, 2);
    assert.equal(detector.push(changed, 1000, 2000), null);
    assert.equal(detector.push(base, 3000, 2000), null);
    assert.equal(detector.push(changed, 5000, 2000), null);
    assert.equal(detector.push(changed, 15000, 2000), null);
    assert.equal(detector.push(changed, 17000, 2000)
      .sampledAt, 15000);
    const invalid = new C.ColorDetector(base, 10, 2);
    assert.throws(() => invalid.push({
      red: NaN,
      green: 0,
      blue: 0
    }, 1000, 2000));
  });
  let storage = load('services/LabStore').labStore;
  await checkAsync('template, batch snapshot and record roundtrip', async () => {
    await storage.init({});
    await storage.saveTemplate(schema);
    const created = await storage.createBatch('第一次实验', '备注', schema);
    batch.id = created.id;
    const row = {
      ...record('persisted', now),
      batchId: created.id
    };
    await storage.saveRecord(row, created, false);
    assert.deepEqual((await storage.records(created.id))[0], row);
    const changed = {
      ...schema,
      name: '修改后的模板',
      fields: schema.fields.map(field => ({
        ...field,
        name: field.name + '新'
      }))
    };
    await storage.saveTemplate(changed);
    assert.equal((await storage.batches())[0].schema.fields[0].name, '起始值');
    assert.equal((await storage.template()).fields[0].name, '起始值新');
  });
  await checkAsync('camera events persist separately and retry cannot duplicate or undo a review', async () => {
    const batch = (await storage.batches())[0];
    const time = Date.now();
    const event = {
      id: 'camera-test',
      batchId: batch.id,
      sampledAt: time,
      detectedAt: time,
      baseline: {
        red: 100,
        green: 100,
        blue: 100
      },
      current: {
        red: 180,
        green: 100,
        blue: 100
      },
      difference: 18,
      region: {
        x: 0.25,
        y: 0.25,
        width: 0.5,
        height: 0.5
      },
      threshold: 10,
      consecutive: 3,
      intervalMs: 2000,
      photoPath: '/private/camera-test.jpg',
      baselinePath: '/private/baseline.jpg',
      confirmedAt: null,
      note: ''
    };
    const count = (await storage.records(batch.id)).length;
    await storage.saveCameraEvent(event);
    await storage.saveCameraEvent(event);
    assert.equal((await storage.cameraEvents(batch.id)).length, 1);
    assert.equal((await storage.records(batch.id)).length, count);
    await storage.confirmCameraEvent(event.id, batch.id, time, '人工核对');
    await storage.saveCameraEvent(event);
    const saved = (await storage.cameraEvents(batch.id))[0];
    assert.equal(saved.confirmedAt, time);
    assert.equal(saved.sampledAt, time);
    assert.equal(saved.note, '人工核对');
    assert.equal((await storage.cameraEvents('another-batch')).length, 0);
    await assert.rejects(storage.confirmCameraEvent(event.id, 'another-batch', time, ''), /无效/);
    await assert.rejects(storage.confirmCameraEvent(event.id, batch.id, time + 86400000, ''), /无效/);
    await assert.rejects(storage.saveCameraEvent({
      ...event,
      id: 'invalid',
      batchId: 'missing'
    }), /无效/);
    cache.delete(path.resolve(root, 'services/LabStore.ets'));
    storage = load('services/LabStore').labStore;
    await storage.init({});
    assert.equal((await storage.cameraEvents(batch.id))[0].note, '人工核对');
  });
  await checkAsync('duplicate record IDs cannot insert twice', async () => {
    const created = (await storage.batches())[0];
    const row = (await storage.records(created.id))[0];
    await assert.rejects(storage.saveRecord(row, created, false), /duplicate/);
    assert.equal((await storage.records(created.id)).length, 1);
  });
  await checkAsync('edit, formula recomputation and delete isolation', async () => {
    const created = (await storage.batches())[0];
    const row = (await storage.records(created.id))[0];
    row.values[1].value = '50';
    await storage.saveRecord(row, created, true);
    assert.equal(A.metric((await storage.records(created.id))[0], created, 'ratio')
      .value, 50);
    await assert.rejects(storage.saveRecord({
      ...row,
      id: 'nonexistent'
    }, created, true), /不存在/);
    await assert.rejects(storage.saveRecord({
      ...row,
      batchId: 'wrong'
    }, created, false), /不匹配/);
  });
  await checkAsync('API settings persist with the key in encrypted assets, never Preferences', async () => {
    await storage.saveApiConfig({
      endpoint: 'https://example.invalid/parse',
      protocol: 'structured',
      model: ''
    }, 'TEST_ONLY_SECRET');
    assert.equal(Buffer.from(assets.get('lab_api_key'))
      .toString('utf8'), 'TEST_ONLY_SECRET');
    assert.equal((await storage.apiConfig()).endpoint, 'https://example.invalid/parse');
    assert.equal(JSON.stringify([...settings]), '[[' + '"endpoint","https://example.invalid/parse"],["model",""],["protocol","structured"]]');
  });
  await checkAsync('reopening store restores data and saved API key', async () => {
    cache.delete(path.resolve(root, 'services/LabStore.ets'));
    storage = load('services/LabStore').labStore;
    await storage.init({});
    assert.equal(storage.sessionKey, 'TEST_ONLY_SECRET');
    const created = (await storage.batches())[0];
    assert.equal((await storage.records(created.id)).length, 1);
  });
  await checkAsync('concurrent initialization waits until encrypted key is restored', async () => {
    let release;
    assetReadDelay = new Promise(resolve => {
      release = resolve;
    });
    cache.delete(path.resolve(root, 'services/LabStore.ets'));
    const reopened = load('services/LabStore').labStore;
    const first = reopened.init({});
    for (let i = 0; i < 15; i++)
      await Promise.resolve();
    let ready = false;
    const second = reopened.init({})
      .then(() => {
        ready = true;
      });
    await Promise.resolve();
    assert.equal(ready, false);
    release();
    await Promise.all([first, second]);
    assert.equal(reopened.sessionKey, 'TEST_ONLY_SECRET');
    assetReadDelay = null;
  });
  await checkAsync('changing the key overwrites the encrypted asset', async () => {
    await storage.saveApiConfig(await storage.apiConfig(), 'REPLACED_TEST_SECRET');
    cache.delete(path.resolve(root, 'services/LabStore.ets'));
    storage = load('services/LabStore').labStore;
    await storage.init({});
    assert.equal(storage.sessionKey, 'REPLACED_TEST_SECRET');
    assert.equal(assets.size, 1);
  });
  await checkAsync('failed encrypted key write preserves old settings and key', async () => {
    const before = JSON.stringify([...settings]);
    failAssetWrite = true;
    try {
      await assert.rejects(storage.saveApiConfig({
        endpoint: 'https://changed.invalid',
        model: 'changed',
        protocol: 'openai'
      }, 'NEW_SECRET'), /密钥保存失败/);
      assert.equal(storage.sessionKey, 'REPLACED_TEST_SECRET');
      assert.equal(Buffer.from(assets.get('lab_api_key'))
        .toString('utf8'), 'REPLACED_TEST_SECRET');
      assert.equal(JSON.stringify([...settings]), before);
    } finally {
      failAssetWrite = false;
    }
  });
  await checkAsync('clearing the key removes the encrypted asset and stays cleared after restart', async () => {
    await storage.saveApiConfig(await storage.apiConfig(), '');
    assert.equal(assets.size, 0);
    await storage.saveApiConfig(await storage.apiConfig(), '');
    cache.delete(path.resolve(root, 'services/LabStore.ets'));
    storage = load('services/LabStore').labStore;
    await storage.init({});
    assert.equal(storage.sessionKey, '');
    assert.equal(storage.keyError, '');
  });
  await checkAsync('asset read failure keeps manual storage usable and shows a warning', async () => {
    failAssetRead = true;
    try {
      cache.delete(path.resolve(root, 'services/LabStore.ets'));
      const reopened = load('services/LabStore').labStore;
      await reopened.init({});
      assert.equal(reopened.sessionKey, '');
      assert.match(reopened.keyError, /读取失败/);
      assert.ok((await reopened.batches()).length);
    } finally {
      failAssetRead = false;
    }
  });
  await checkAsync('demo is separate and creates 24 marked records', async () => {
    const previousTemplate = await storage.template();
    const demo = await storage.createDemo();
    assert.equal(demo.demo, true);
    const rows = await storage.records(demo.id);
    assert.equal(rows.length, 24);
    assert.ok(rows.every(row => row.source === '演示'));
    assert.deepEqual(await storage.template(), previousTemplate);
  });
  await checkAsync('failed demo rolls back all new data', async () => {
    const before = (await storage.batches()).map(batch => batch.id);
    failRecordInsert = true;
    await assert.rejects(storage.createDemo(), /STORAGE_FAILURE/);
    failRecordInsert = false;
    assert.deepEqual((await storage.batches()).map(batch => batch.id), before);
  });
  await checkAsync('delete removes only requested record', async () => {
    const ordinary = (await storage.batches()).find(batch => !batch.demo);
    const row = (await storage.records(ordinary.id))[0];
    await storage.deleteRecord(row);
    assert.equal((await storage.records(ordinary.id)).length, 0);
    const demo = (await storage.batches()).find(batch => batch.demo);
    assert.equal((await storage.records(demo.id)).length, 24);
  });
  const Speech = load('services/LabSpeech');
  await checkAsync('denied microphone permission does not initialize ASR', async () => {
    permission = -1;
    const before = engineCreates;
    await assert.rejects(new Speech.LabSpeech().transcribe({}, () => { }), /权限/);
    assert.equal(engineCreates, before);
    permission = 0;
  });
  await checkAsync('voice completion, consecutive sessions and resource release', async () => {
    const speech = new Speech.LabSpeech();
    let partial = '';
    const first = speech.transcribe({}, text => {
      partial = text;
    });
    await new Promise(resolve => setTimeout(resolve, 5));
    await speech.stop();
    assert.equal(await first, '当前读数42');
    assert.equal(partial, '当前读数42');
    const second = speech.transcribe({}, () => { });
    await new Promise(resolve => setTimeout(resolve, 5));
    await speech.stop();
    assert.equal(await second, '当前读数42');
    await speech.release();
    assert.ok(stopped >= 2);
    assert.ok(releases >= 1);
  });
  await checkAsync('release rejects pending recognition and ignores late callbacks', async () => {
    const speech = new Speech.LabSpeech();
    let partial = '';
    const pending = speech.transcribe({}, text => {
      partial = text;
    });
    const rejected = assert.rejects(pending, /取消/);
    await new Promise(resolve => setTimeout(resolve, 5));
    const old = sessions.at(-1);
    await speech.release();
    await rejected;
    listener.onResult(old, {
      result: '迟到回调',
      isLast: true
    });
    assert.equal(partial, '');
  });
  const Camera = load('services/LabCamera');
  await checkAsync('denied camera permission does not open a camera', async () => {
    permission = -1;
    const client = new Camera.LabCamera();
    await assert.rejects(client.start({}, 'surface', 2000, () => { }, () => { }), /摄像头权限/);
    assert.equal(client.input, null);
    permission = 0;
  });
  await checkAsync('unsupported camera streams produce an actionable error', async () => {
    const client = new Camera.LabCamera();
    await assert.rejects(client.start({}, 'surface', 2000, () => { }, () => { }), /不支持/);
    assert.equal(client.session, null);
  });
  await checkAsync('camera cleanup continues after native errors and repeated release is safe', async () => {
    const client = new Camera.LabCamera();
    const released = [];
    client.session = {
      stop: () => {
        throw new Error('not started');
      },
      release: async () => released.push('session')
    };
    client.preview = {
      release: async () => released.push('preview')
    };
    client.photo = {
      release: async () => released.push('photo')
    };
    client.input = {
      close: async () => released.push('input')
    };
    client.receiver = {
      off: () => {
        throw new Error('already detached');
      },
      release: async () => released.push('receiver')
    };
    await client.release();
    await client.release();
    assert.deepEqual(released, ['session', 'preview', 'photo', 'input', 'receiver']);
    assert.equal(client.receiver, null);
  });
  await checkAsync('sum example populates an empty batch, teaches 10 + 20 and preserves other batches', async () => {
    await storage.saveTemplate(schema);
    const batch = await storage.createBatch('求和教学测试', '', schema);
    const before = (await storage.batches()).filter(item => item.id !== batch.id);
    await storage.fillSumExample(batch.id);
    const after = (await storage.batches()).find(item => item.id === batch.id);
    const rows = await storage.records(batch.id);
    assert.equal(after.demo, true);
    assert.deepEqual(after.schema.fields.map(item => item.name), ['第一段时间', '第二段时间']);
    assert.equal(rows.length, 1);
    assert.equal(A.metric(rows[0], after, after.schema.formulas[0].id)
      .value, 30);
    assert.equal((await storage.template()).name, '求和示例');
    assert.deepEqual((await storage.batches()).filter(item => item.id !== batch.id), before);
    await assert.rejects(storage.fillSumExample(batch.id), /没有数据/);
    assert.equal((await storage.records(batch.id)).length, 1);
  });
  await checkAsync('sum example rolls back template and batch if the sample cannot be saved', async () => {
    await storage.saveTemplate(schema);
    const batch = await storage.createBatch('求和失败测试', '', schema);
    failRecordInsert = true;
    try {
      await assert.rejects(storage.fillSumExample(batch.id), /SIMULATED_STORAGE_FAILURE/);
    } finally {
      failRecordInsert = false;
    }
    assert.deepEqual((await storage.batches()).find(item => item.id === batch.id), batch);
    assert.deepEqual(await storage.template(), schema);
    assert.equal((await storage.records(batch.id)).length, 0);
  });
  await checkAsync('batch deletion removes its records and camera events but preserves template and other batches', async () => {
    const batch = await storage.createBatch('删除教学测试', '', schema);
    await storage.fillSumExample(batch.id);
    const time = Date.now();
    const event = {
      id: 'delete-camera-test',
      batchId: batch.id,
      sampledAt: time,
      detectedAt: time,
      baseline: {
        red: 100,
        green: 100,
        blue: 100
      },
      current: {
        red: 180,
        green: 100,
        blue: 100
      },
      difference: 18,
      region: {
        x: 0.25,
        y: 0.25,
        width: 0.5,
        height: 0.5
      },
      threshold: 10,
      consecutive: 3,
      intervalMs: 2000,
      photoPath: '/app/files/camera_events/change.jpg',
      baselinePath: '/app/files/camera_events/base.jpg',
      confirmedAt: null,
      note: ''
    };
    await storage.saveCameraEvent(event);
    const others = (await storage.batches()).filter(item => item.id !== batch.id);
    const recordCount = tables.records.size - 1;
    const currentTemplate = await storage.template();
    const paths = await storage.deleteBatch(batch.id);
    assert.deepEqual(paths.sort(), [event.photoPath, event.baselinePath].sort());
    assert.equal((await storage.records(batch.id)).length, 0);
    assert.equal((await storage.cameraEvents(batch.id)).length, 0);
    assert.equal(tables.records.size, recordCount);
    assert.deepEqual(await storage.batches(), others);
    assert.deepEqual(await storage.template(), currentTemplate);
    await assert.rejects(storage.deleteBatch(batch.id), /不存在/);
  });
  await checkAsync('failed batch deletion restores all removed data', async () => {
    const batch = await storage.createBatch('删除回滚测试', '', schema);
    await storage.fillSumExample(batch.id);
    const before = (await storage.batches()).find(item => item.id === batch.id);
    const records = await storage.records(batch.id);
    failDeleteTable = 'camera_events';
    try {
      await assert.rejects(storage.deleteBatch(batch.id), /SIMULATED_DELETE_FAILURE/);
    } finally {
      failDeleteTable = '';
    }
    assert.deepEqual((await storage.batches()).find(item => item.id === batch.id), before);
    assert.deepEqual(await storage.records(batch.id), records);
  });
  check('batch image cleanup is scoped, verified and reports failed images', () => {
    const valid = '/app/files/camera_events/change.jpg';
    const locked = '/app/files/camera_events/locked.jpg';
    const unrelated = '/app/files/other.jpg';
    photoFiles.add(valid);
    photoFiles.add(locked);
    photoFiles.add(unrelated);
    const failed = Camera.removeCameraPhotos({
      filesDir: '/app/files'
    }, [valid, locked, unrelated, '/app/files/camera_events/../other.jpg']);
    assert.equal(failed, 3);
    assert.equal(photoFiles.has(valid), false);
    assert.equal(photoFiles.has(unrelated), true);
    assert.deepEqual(removedPhotos, [valid]);
  });
  console.log(`\n${checks} checks passed. Platform APIs mocked; no device/runtime claim.`);
}
main()
  .catch(error => {
    console.error(error);
    process.exitCode = 1;
  });

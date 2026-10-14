import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { CameraEvent, validRegion } from '../model/ColorMonitor';
import { normalizeApiConfig } from './ApiEndpoint';
import { common } from '@kit.AbilityKit';
import { preferences, relationalStore } from '@kit.ArkData';
import { ApiConfig, Batch, emptyTemplate, LabRecord, makeId, Template } from '../model/Lab';
import { validateRecord, validateTemplate } from '../model/Analysis';

class LabStore {
  private db: relationalStore.RdbStore | null = null;
  private prefs: preferences.Preferences | null = null;
  private opening: Promise<void> | null = null;
  private readonly config: relationalStore.StoreConfig = {
    name: 'photoelectric_lab.db',
    securityLevel: relationalStore.SecurityLevel.S1
  };
  // Cached for requests; persisted only in the platform's encrypted asset store.
  sessionKey: string = '';
  keyError: string = '';
  private readonly keyAlias: Uint8Array = new util.TextEncoder().encodeInto('lab_api_key');

  async init(context: common.UIAbilityContext): Promise<void> {
    if (this.db)
      return;
    if (!this.opening)
      this.opening = this.open(context);
    try {
      await this.opening;
    } finally {
      this.opening = null;
    }
  }

  private async open(context: common.UIAbilityContext): Promise<void> {
    const db = await relationalStore.getRdbStore(context, this.config);
    await db.executeSql('CREATE TABLE IF NOT EXISTS template (id TEXT PRIMARY KEY, payload TEXT NOT NULL)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS batches (id TEXT PRIMARY KEY, started_at INTEGER NOT NULL, payload TEXT NOT NULL)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS records (id TEXT PRIMARY KEY, batch_id TEXT NOT NULL, sampled_at INTEGER NOT NULL, payload TEXT NOT NULL)');
    await db.executeSql('CREATE INDEX IF NOT EXISTS records_batch_time ON records(batch_id, sampled_at)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS camera_events (id TEXT PRIMARY KEY, batch_id TEXT NOT NULL, sampled_at INTEGER NOT NULL, payload TEXT NOT NULL)');
    await db.executeSql('CREATE INDEX IF NOT EXISTS camera_events_batch_time ON camera_events(batch_id, sampled_at)');
    this.prefs = await preferences.getPreferences(context, {
      name: 'lab_settings'
    });
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.keyAlias);
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const rows = await asset.query(query);
      if (rows.length) {
        const secret = rows[0].get(asset.Tag.SECRET) as Uint8Array;
        this.sessionKey = util.TextDecoder.create('utf-8')
          .decodeToString(secret);
      }
    } catch (error) {
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND)
        this.keyError = '已保存的 API 密钥读取失败，请在设置中重新保存。手动录入仍可使用。';
    }
    this.db = db;
  }

  private database(): relationalStore.RdbStore {
    if (!this.db)
      throw new Error('数据库尚未就绪，请返回首页重试');
    return this.db;
  }

  private async payloads(predicates: relationalStore.RdbPredicates): Promise<string[]> {
    const rows = await this.database()
      .query(predicates, ['payload']);
    const result: string[] = [];
    try {
      while (rows.goToNextRow())
        result.push(rows.getString(rows.getColumnIndex('payload')));
    } finally {
      rows.close();
    }
    return result;
  }

  async template(): Promise<Template> {
    const rows = await this.payloads(new relationalStore.RdbPredicates('template').equalTo('id', 'current'));
    return rows.length ? JSON.parse(rows[0]) as Template : emptyTemplate();
  }

  async saveTemplate(schema: Template): Promise<void> {
    const error = validateTemplate(schema);
    if (error)
      throw new Error(error);
    await this.database()
      .insert('template', {
        id: 'current',
        payload: JSON.stringify(schema)
      }, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async batches(): Promise<Batch[]> {
    const rows = await this.payloads(new relationalStore.RdbPredicates('batches').orderByDesc('started_at'));
    return rows.map((row: string) => JSON.parse(row) as Batch);
  }

  async createBatch(name: string, note: string, schema: Template, demo: boolean = false): Promise<Batch> {
    if (!name.trim())
      throw new Error('请填写实验批次名称');
    const error = validateTemplate(schema);
    if (error)
      throw new Error(error);
    const batch: Batch = {
      id: makeId('b'),
      name: name.trim(),
      note: note.trim(),
      startedAt: Date.now(),
      schema: JSON.parse(JSON.stringify(schema)) as Template,
      demo: demo
    };
    await this.database()
      .insert('batches', {
        id: batch.id,
        started_at: batch.startedAt,
        payload: JSON.stringify(batch)
      });
    return batch;
  }

  async records(batchId: string): Promise<LabRecord[]> {
    const rows = await this.payloads(new relationalStore.RdbPredicates('records').equalTo('batch_id', batchId)
      .orderByDesc('sampled_at'));
    return rows.map((row: string) => JSON.parse(row) as LabRecord);
  }

  async saveRecord(record: LabRecord, batch: Batch, editing: boolean): Promise<void> {
    if (record.batchId !== batch.id)
      throw new Error('记录与实验批次不匹配');
    const error = validateRecord(record, batch.schema);
    if (error)
      throw new Error(error);
    const bucket: relationalStore.ValuesBucket = {
      id: record.id,
      batch_id: record.batchId,
      sampled_at: record.sampledAt,
      payload: JSON.stringify(record)
    };
    if (editing) {
      const changed = await this.database()
        .update(bucket, new relationalStore.RdbPredicates('records').equalTo('id', record.id)
          .equalTo('batch_id', batch.id));
      if (changed !== 1)
        throw new Error('记录已不存在，请重新载入');
    } else {
      await this.database()
        .insert('records', bucket);
    }
  }

  async deleteRecord(record: LabRecord): Promise<void> {
    await this.database()
      .delete(new relationalStore.RdbPredicates('records').equalTo('id', record.id)
        .equalTo('batch_id', record.batchId));
  }

  async cameraEvents(batchId: string): Promise<CameraEvent[]> {
    const rows = await this.payloads(new relationalStore.RdbPredicates('camera_events').equalTo('batch_id', batchId)
      .orderByDesc('sampled_at'));
    return rows.map((row: string) => JSON.parse(row) as CameraEvent);
  }

  async saveCameraEvent(event: CameraEvent): Promise<void> {
    const batch = (await this.batches()).find((item) => item.id === event.batchId);
    if (!batch || !validRegion(event.region) || !event.id || !event.photoPath || !event.baselinePath ||
      !Number.isFinite(event.sampledAt) || event.sampledAt < batch.startedAt ||
      !Number.isFinite(event.detectedAt) || event.detectedAt < event.sampledAt || event.detectedAt > Date.now()) {
      throw new Error('变色记录的批次、图像或时间无效');
    }
    // The same pending detection can be retried without duplicating it or overwriting a review.
    await this.database()
      .insert('camera_events', {
        id: event.id,
        batch_id: event.batchId,
        sampled_at: event.sampledAt,
        payload: JSON.stringify(event)
      }, relationalStore.ConflictResolution.ON_CONFLICT_IGNORE);
  }

  async confirmCameraEvent(id: string, batchId: string, time: number, note: string): Promise<void> {
    const event = (await this.cameraEvents(batchId)).find((item) => item.id === id);
    const batch = (await this.batches()).find((item) => item.id === batchId);
    if (!event || !batch || !Number.isFinite(time) || time < batch.startedAt || time > Date.now()) {
      throw new Error('变色记录或校正时间无效');
    }
    event.confirmedAt = time;
    event.note = note.trim();
    const changed = await this.database()
      .update({
        id: event.id,
        batch_id: event.batchId,
        sampled_at: event.sampledAt,
        payload: JSON.stringify(event)
      }, new relationalStore.RdbPredicates('camera_events').equalTo('id', id)
        .equalTo('batch_id', batchId));
    if (changed !== 1) {
      throw new Error('记录已不存在，请重新载入');
    }
  }

  async deleteBatch(id: string): Promise<string[]> {
    const db = this.database();
    db.beginTransaction();
    try {
      const batch = (await this.batches()).find((item) => item.id === id);
      if (!batch) {
        throw new Error('批次已不存在，请重新载入');
      }
      const events = await this.cameraEvents(id);
      const paths: string[] = [];
      events.forEach((event) => {
        [event.photoPath, event.baselinePath].forEach((path) => {
          if (path && !paths.includes(path)) {
            paths.push(path);
          }
        });
      });
      await db.delete(new relationalStore.RdbPredicates('records').equalTo('batch_id', id));
      await db.delete(new relationalStore.RdbPredicates('camera_events').equalTo('batch_id', id));
      const changed = await db.delete(new relationalStore.RdbPredicates('batches').equalTo('id', id));
      if (changed !== 1) {
        throw new Error('批次已不存在，请重新载入');
      }
      db.commit();
      return paths;
    } catch (error) {
      db.rollBack();
      throw new Error((error as Error).message || '批次删除失败');
    }
  }

  async fillSumExample(id: string): Promise<void> {
    const db = this.database();
    db.beginTransaction();
    try {
      const batch = (await this.batches()).find((item) => item.id === id);
      if (!batch) {
        throw new Error('批次不存在');
      }
      if ((await this.records(id)).length || (await this.cameraEvents(id)).length) {
        throw new Error('只能向没有数据的批次填入示例，请先新建空批次');
      }
      const current = await this.template();
      const updateTemplate = JSON.stringify(current) === JSON.stringify(batch.schema);
      const first = makeId('f');
      const second = makeId('f');
      const schema: Template = {
        name: '求和示例',
        fields: [
          {
            id: first,
            name: '第一段时间',
            unit: 'min',
            kind: 'number',
            required: true
          },
          {
            id: second,
            name: '第二段时间',
            unit: 'min',
            kind: 'number',
            required: true
          }
        ],
        formulas: [
          {
            id: makeId('c'),
            name: '求和',
            unit: 'min',
            expression: `{${first}}+{${second}}`
          }
        ]
      };
      batch.schema = schema;
      batch.demo = true;
      batch.note = [batch.note, '教学示例：10 min + 20 min = 30 min，非真实实验数据。'].filter((text) => !!text)
        .join('\n');
      await db.update({
        id: batch.id,
        started_at: batch.startedAt,
        payload: JSON.stringify(batch)
      }, new relationalStore.RdbPredicates('batches').equalTo('id', id));
      if (updateTemplate) {
        await this.saveTemplate(schema);
      }
      const time = Date.now();
      await this.saveRecord({
        id: makeId('sum_example'),
        batchId: id,
        sampledAt: time,
        savedAt: time,
        source: '教学示例',
        original: '第一段时间 10 min，第二段时间 20 min，求和 30 min。非真实实验数据。',
        values: [
          {
            fieldId: first,
            value: '10'
          },
          {
            fieldId: second,
            value: '20'
          }
        ]
      }, batch, false);
      db.commit();
    } catch (error) {
      db.rollBack();
      throw new Error((error as Error).message || '示例填写失败');
    }
  }

  async apiConfig(): Promise<ApiConfig> {
    if (!this.prefs)
      throw new Error('设置尚未就绪');
    return normalizeApiConfig({
      endpoint: await this.prefs.get('endpoint', '') as string,
      model: await this.prefs.get('model', '') as string,
      protocol: await this.prefs.get('protocol', 'structured') as string
    });
  }

  async saveApiConfig(config: ApiConfig, key: string = this.sessionKey): Promise<void> {
    if (!this.prefs)
      throw new Error('设置尚未就绪');
    config = normalizeApiConfig(config);
    if (config.endpoint && !/^https:\/\/[^\s]+$/.test(config.endpoint))
      throw new Error('API 地址需为完整 HTTPS 地址');
    key = key.trim();
    try {
      if (key) {
        const attributes: asset.AssetMap = new Map();
        attributes.set(asset.Tag.ALIAS, this.keyAlias);
        attributes.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(key));
        attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_POWERED_ON);
        attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
        await asset.add(attributes);
      } else {
        try {
          const query: asset.AssetMap = new Map();
          query.set(asset.Tag.ALIAS, this.keyAlias);
          await asset.remove(query);
        } catch (error) {
          if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND)
            throw new Error('密钥移除失败');
        }
      }
    } catch (error) {
      throw new Error('API 密钥保存失败，请重试；原密钥仍保留。');
    }
    await this.prefs.put('endpoint', config.endpoint.trim());
    await this.prefs.put('model', config.model.trim());
    await this.prefs.put('protocol', config.protocol);
    await this.prefs.flush();
    this.sessionKey = key;
    this.keyError = "";
  }

  async createDemo(): Promise<Batch> {
    const schema: Template = {
      name: '演示：数据记录与计算（非真实实验）',
      fields: [
        {
          id: 'demo_initial',
          name: '起始读数',
          kind: 'number',
          unit: '演示单位',
          required: true
        },
        {
          id: 'demo_current',
          name: '当前读数',
          kind: 'number',
          unit: '演示单位',
          required: true
        },
        {
          id: 'demo_group',
          name: '样品组别',
          kind: 'category',
          unit: '',
          required: true
        }
      ],
      formulas: [{
        id: 'demo_change',
        name: '读数变化百分比',
        expression: '({demo_initial}-{demo_current})/{demo_initial}*100',
        unit: '%'
      }]
    };
    const db = this.database();
    db.beginTransaction();
    try {
      const batch = await this.createBatch('演示批次 · 非真实实验', '用于验证录入、公式和图表，不代表材料性能或专业实验结论。', schema, true);
      for (let i = 0; i < 24; i++) {
        const record: LabRecord = {
          id: makeId('demo'),
          batchId: batch.id,
          sampledAt: batch.startedAt - (23 - i) * 12 * 3600000,
          savedAt: batch.startedAt,
          source: '演示',
          original: '内置演示数据，非真实实验',
          values: [
            {
              fieldId: 'demo_initial',
              value: '100'
            }, {
              fieldId: 'demo_current',
              value: `${100 - i * 2}`
            },
            {
              fieldId: 'demo_group',
              value: i % 2 === 0 ? 'A组' : 'B组'
            }
          ]
        };
        await this.saveRecord(record, batch, false);
      }
      db.commit();
      return batch;
    } catch (error) {
      db.rollBack();
      throw new Error((error as Error).message || '操作失败，请重试');
    }
  }
}
export const labStore = new LabStore();

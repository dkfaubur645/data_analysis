import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';

export class LabSpeech {
  private engine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private capturer: audio.AudioCapturer | null = null;
  private session: string = '';
  private generation: number = 0;
  private active: boolean = false;
  private completing: boolean = false;
  private releasing: Promise<void> | null = null;
  private result: string = '';
  private resolve: ((text: string) => void) | null = null;
  private reject: ((error: Error) => void) | null = null;
  private timer: number = -1;
  private readData = (buffer: ArrayBuffer): void => {
    if (this.active && this.engine && this.session)
      this.engine.writeAudio(this.session, new Uint8Array(buffer));
  };

  async transcribe(context: common.UIAbilityContext, onPartial: (text: string) => void): Promise<string> {
    if (this.releasing)
      await this.releasing;
    if (this.active || this.resolve)
      throw new Error('正在录音或等待识别完成');
    const token = ++this.generation;
    const permission = await abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(context, ['ohos.permission.MICROPHONE']);
    if (token !== this.generation)
      throw new Error('录音已取消');
    if (permission.authResults[0] !== 0)
      throw new Error('未获得麦克风权限，可以继续手动输入');
    try {
      if (!this.engine)
        this.engine = await speechRecognizer.createEngine({
          language: 'zh-CN',
          online: 1
        });
      if (token !== this.generation) {
        await this.release();
        throw new Error('录音已取消');
      }
      if (!this.capturer) {
        this.capturer = await audio.createAudioCapturer({
          streamInfo: {
            samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
            channels: audio.AudioChannel.CHANNEL_1,
            sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
            encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
          },
          capturerInfo: {
            source: audio.SourceType.SOURCE_TYPE_MIC,
            capturerFlags: 0
          }
        });
        this.capturer.on('readData', this.readData);
      }
      if (token !== this.generation) {
        await this.release();
        throw new Error('录音已取消');
      }
      this.session = `lab_${Date.now()}`;
      this.result = '';
      const promise = new Promise<string>((resolve, reject) => {
        this.resolve = resolve;
        this.reject = reject;
      });
      this.engine.setListener({
        onStart: (id: string, message: string): void => { },
        onResult: (id: string, result: speechRecognizer.SpeechRecognitionResult): void => {
          if (id !== this.session || token !== this.generation)
            return;
          this.result = result.result;
          onPartial(this.result);
        },
        onComplete: (id: string): void => {
          if (id === this.session && token === this.generation)
            this.complete();
        },
        onError: (id: string, code: number, message: string): void => {
          if (id === this.session && token === this.generation)
            this.complete(new Error(`语音识别失败（${code}），可修改文字或手动输入`));
        },
        onEvent: (id: string, code: number, message: string): void => { }
      });
      this.active = true;
      this.timer = setTimeout(() => {
        this.stop()
          .catch(() => this.complete(new Error('录音停止失败')));
      }, 60000);
      try {
        this.engine.startListening({
          sessionId: this.session,
          audioInfo: {
            audioType: 'pcm',
            sampleRate: 16000,
            soundChannel: 1,
            sampleBit: 16
          }
        });
        await this.capturer.start();
      } catch (error) {
        this.complete(new Error('无法启动录音，请检查设备语音能力'));
      }
      const text = await promise;
      if (token !== this.generation)
        throw new Error('录音已取消');
      return text;
    } catch (error) {
      await this.release();
      throw new Error((error as Error).message || '操作失败，请重试');
    }
  }

  async stop(): Promise<void> {
    if (!this.session || !this.engine || !this.resolve)
      return;
    if (this.active && this.capturer)
      await this.capturer.stop();
    this.active = false;
    if (this.timer !== -1)
      clearTimeout(this.timer);
    this.timer = setTimeout(() => this.complete(new Error('识别等待超时，已有文字已保留')), 10000);
    this.engine.finish(this.session);
  }

  private complete(error?: Error): void {
    if (this.completing)
      return;
    this.completing = true;
    if (this.timer !== -1)
      clearTimeout(this.timer);
    this.timer = -1;
    this.active = false;
    this.session = '';
    const settle = (failure?: Error): void => {
      const resolve = this.resolve;
      const reject = this.reject;
      this.resolve = null;
      this.reject = null;
      this.completing = false;
      if (failure)
        reject?.(failure); else
        resolve?.(this.result);
    };
    const capturer = this.capturer;
    if (capturer && capturer.state === audio.AudioState.STATE_RUNNING) {
      capturer.stop()
        .then(() => settle(error))
        .catch(() => settle(error || new Error('麦克风停止失败，请重试')));
    } else
      settle(error);
  }

  async release(): Promise<void> {
    ++this.generation;
    if (!this.releasing)
      this.releasing = this.dispose();
    const releasing = this.releasing;
    try {
      await releasing;
    } finally {
      if (this.releasing === releasing)
        this.releasing = null;
    }
  }

  private async dispose(): Promise<void> {
    const engine = this.engine;
    const capturer = this.capturer;
    this.engine = null;
    this.capturer = null;
    try {
      if (engine && this.session)
        engine.cancel(this.session);
    } finally {
      this.complete(new Error('录音已取消'));
      try {
        if (capturer) {
          capturer.off('readData', this.readData);
          try {
            if (capturer.state === audio.AudioState.STATE_RUNNING)
              await capturer.stop();
          }
          finally {
            await capturer.release();
          }
        }
      } finally {
        if (engine)
          engine.shutdown();
      }
    }
  }
}

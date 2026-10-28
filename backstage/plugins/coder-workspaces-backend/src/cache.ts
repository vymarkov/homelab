type Entry<V> = { value: V; expires: number };

export class TtlCache<V> {
  private readonly store = new Map<string, Entry<V>>();
  private readonly inflight = new Map<string, Promise<V>>();

  constructor(private readonly defaultTtlMs: number) {}

  get(key: string, now = Date.now()): V | undefined {
    const e = this.store.get(key);
    if (!e) {
      return undefined;
    }
    if (now > e.expires) {
      this.store.delete(key);
      return undefined;
    }
    return e.value;
  }

  set(key: string, value: V, ttlMs = this.defaultTtlMs, now = Date.now()) {
    this.store.set(key, { value, expires: now + ttlMs });
  }

  delete(key: string) {
    this.store.delete(key);
  }

  async getOrLoad(
    key: string,
    load: () => Promise<V>,
    ttlMs = this.defaultTtlMs,
  ): Promise<V> {
    return this.getOrLoadTtl(key, async () => ({ value: await load(), ttlMs }));
  }

  async getOrLoadTtl(
    key: string,
    load: () => Promise<{ value: V; ttlMs: number | null }>,
  ): Promise<V> {
    const hit = this.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const pending = this.inflight.get(key);
    if (pending) {
      return pending;
    }
    const p = load().then(
      ({ value, ttlMs }) => {
        if (ttlMs !== null) {
          this.set(key, value, ttlMs);
        }
        this.inflight.delete(key);
        return value;
      },
      err => {
        this.inflight.delete(key);
        throw err;
      },
    );
    this.inflight.set(key, p);
    return p;
  }
}

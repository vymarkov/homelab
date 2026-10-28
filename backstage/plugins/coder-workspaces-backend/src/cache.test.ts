import { TtlCache } from './cache';

describe('TtlCache', () => {
  it('expires entries', () => {
    const c = new TtlCache<string>(1000);
    c.set('a', 'v', 1000, 0);
    expect(c.get('a', 500)).toBe('v');
    expect(c.get('a', 1001)).toBeUndefined();
  });

  it('de-duplicates in-flight loads', async () => {
    const c = new TtlCache<number>(60_000);
    let calls = 0;
    let release!: (n: number) => void;
    const gate = new Promise<number>(r => {
      release = r;
    });
    const load = () => {
      calls += 1;
      return gate;
    };
    const p1 = c.getOrLoad('k', load);
    const p2 = c.getOrLoad('k', load);
    release(7);
    expect(await p1).toBe(7);
    expect(await p2).toBe(7);
    expect(calls).toBe(1);
  });

  it('does not cache when ttlMs is null', async () => {
    const c = new TtlCache<string>(60_000);
    await c.getOrLoadTtl('k', async () => ({ value: 'x', ttlMs: null }));
    expect(c.get('k')).toBeUndefined();
  });
});

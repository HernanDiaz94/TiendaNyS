import { describe, expect, it } from 'vitest';

import { DEMO_MODE_KEY, demoExitHref, resolveDemoMode } from './demoMode.js';

function fakeStorage(initial = {}) {
  const data = new Map(Object.entries(initial));
  return {
    data,
    getItem: (key) => (data.has(key) ? data.get(key) : null),
    setItem: (key, value) => { data.set(key, String(value)); },
    removeItem: (key) => { data.delete(key); },
  };
}

describe('demo mode activable por URL', () => {
  it('se activa con ?demo=1 y queda guardado para la navegacion', () => {
    const storage = fakeStorage();
    expect(resolveDemoMode({ search: '?demo=1', storage })).toBe(true);
    expect(storage.data.get(DEMO_MODE_KEY)).toBe('1');
    expect(resolveDemoMode({ search: '', storage })).toBe(true);
  });

  it('acepta ?demo=true y respeta un flag ya guardado', () => {
    const storage = fakeStorage({ [DEMO_MODE_KEY]: '1' });
    expect(resolveDemoMode({ search: '?demo=true', storage })).toBe(true);
    expect(resolveDemoMode({ search: '?demo=1', storage: fakeStorage() })).toBe(true);
  });

  it('se desactiva con ?demo=0 y limpia el flag', () => {
    const storage = fakeStorage({ [DEMO_MODE_KEY]: '1' });
    expect(resolveDemoMode({ search: '?demo=0', storage })).toBe(false);
    expect(storage.data.has(DEMO_MODE_KEY)).toBe(false);
    expect(resolveDemoMode({ search: '', storage })).toBe(false);
  });

  it('ignora valores desconocidos y funciona sin storage', () => {
    expect(resolveDemoMode({ search: '?demo=xyz', storage: fakeStorage() })).toBe(false);
    expect(resolveDemoMode({ search: '?demo=0' })).toBe(false);
    expect(resolveDemoMode({ search: '?demo=1' })).toBe(true);
  });

  it('la salida vuelve a la misma ruta con demo=0', () => {
    expect(demoExitHref()).toBe('/?demo=0');
  });
});

/**
 * Modo demo activable por URL: ?demo=1 (o ?demo=true).
 * El flag se guarda en sessionStorage para que siga activo al navegar
 * dentro de la SPA, y se limpia con ?demo=0 (o ?demo=false).
 * No expone datos reales: los hooks dejan de usar Supabase mientras está activo.
 */
export const DEMO_MODE_KEY = 'nys-demo-mode';

let memoryDemo = false;

function readDemoParam(search) {
  try {
    return new URLSearchParams(search || '').get('demo');
  } catch {
    return null;
  }
}

export function resolveDemoMode({ search = '', storage = null } = {}) {
  const value = readDemoParam(search);

  if (value === '1' || value === 'true') {
    memoryDemo = true;
    try { storage?.setItem(DEMO_MODE_KEY, '1'); } catch { /* storage bloqueado */ }
    return true;
  }

  if (value === '0' || value === 'false') {
    memoryDemo = false;
    try { storage?.removeItem(DEMO_MODE_KEY); } catch { /* storage bloqueado */ }
    return false;
  }

  if (storage) {
    try { return storage.getItem(DEMO_MODE_KEY) === '1'; } catch { /* storage bloqueado */ }
  }
  return memoryDemo;
}

export function currentDemoMode() {
  if (typeof window === 'undefined') return memoryDemo;
  let storage = null;
  try { storage = window.sessionStorage; } catch { /* storage bloqueado */ }
  return resolveDemoMode({ search: window.location.search, storage });
}

export function demoExitHref() {
  if (typeof window === 'undefined') return '/?demo=0';
  try {
    const url = new URL(window.location.href);
    url.searchParams.set('demo', '0');
    return `${url.pathname}${url.search}${url.hash}`;
  } catch {
    return '/?demo=0';
  }
}

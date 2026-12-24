// =============================================================================
// fake-supabase.js — a tiny in-memory stand-in for the supabase-js client, so
// page tests run offline. It supports exactly the calls the app makes:
//   from(table).select/eq/neq/in/gte/lte/is/order/limit/maybeSingle/single/insert/update/upsert/delete
//   rpc(name, args), auth.*, functions.invoke, storage.from().getPublicUrl/upload
//
// Usage:
//   const fake = createFake({ tables: { products: [...] }, rpc: { place_order: () => ({...}) } });
//   globalThis.supabase = { createClient: () => fake.client };
//   fake.calls  → every write / rpc the app made, for assertions
//   an rpc fake may throw { pgError: { code, message } } to answer as the database does when it refuses
// =============================================================================

export function createFake({ tables = {}, rpc = {}, session = null, factors = [] } = {}) {
  const calls = [];
  const state = { session, factors };

  function from(table) {
    const q = { filters: [], op: 'select', payload: null, one: null };
    const builder = {
      select() { return builder; },
      eq(column, value) { q.filters.push([column, value]); return builder; },
      neq(column, value) { q.filters.push([column, value, 'neq']); return builder; },
      in(column, values) { q.filters.push([column, values, 'in']); return builder; },
      gte(column, value) { q.filters.push([column, value, 'gte']); return builder; },
      lte(column, value) { q.filters.push([column, value, 'lte']); return builder; },
      is(column, value) { q.filters.push([column, value ?? null, 'is']); return builder; },   // .is('col', null)
      order() { return builder; },
      limit() { return builder; },
      maybeSingle() { q.one = 'maybe'; return builder; },
      single() { q.one = 'single'; return builder; },
      insert(payload) { q.op = 'insert'; q.payload = payload; return builder; },
      update(payload) { q.op = 'update'; q.payload = payload; return builder; },
      upsert(payload) { q.op = 'upsert'; q.payload = payload; return builder; },
      delete() { q.op = 'delete'; return builder; },
      then(resolve, reject) { return Promise.resolve(run()).then(resolve, reject); },
    };
    function run() {
      if (q.op !== 'select') calls.push({ type: q.op, table, payload: q.payload, filters: q.filters });
      const rows = (tables[table] ?? []).filter((row) => q.filters.every(([c, v, op]) =>
        op === 'in' ? v.includes(row[c]) : op === 'neq' ? row[c] !== v
          : op === 'gte' ? row[c] >= v : op === 'lte' ? row[c] <= v : op === 'is' ? (row[c] ?? null) === v : row[c] === v));
      if (q.op !== 'select') return { data: q.one ? q.payload : (Array.isArray(q.payload) ? q.payload : null), error: null };
      if (q.one) return { data: rows[0] ?? null, error: null };
      return { data: rows, error: null };
    }
    return builder;
  }

  const client = {
    from,
    rpc: async (name, args) => {
      calls.push({ type: 'rpc', name, args });
      if (!rpc[name]) return { data: null, error: { message: `no fake for rpc ${name}` } };
      // A fake may refuse the way the database does: throw { pgError: { code: '42501', message: '…' } }.
      try { return { data: await rpc[name](args), error: null }; } catch (thrown) {
        if (thrown && thrown.pgError) return { data: null, error: thrown.pgError };
        throw thrown;
      }
    },
    auth: {
      getSession: async () => ({ data: { session: state.session }, error: null }),
      signInWithPassword: async ({ email }) => {
        if (email === 'bad@example.com') return { data: null, error: { message: 'Invalid login credentials' } };
        if (email === 'unconfirmed@example.com') return { data: null, error: { message: 'Email not confirmed' } };
        state.session = { user: { id: 'u-' + email, email } };
        return { data: { session: state.session }, error: null };
      },
      signUp: async (payload) => { calls.push({ type: 'signUp', payload }); return { data: { session: null }, error: null }; },
      signOut: async () => { state.session = null; return { error: null }; },
      resetPasswordForEmail: async () => ({ data: {}, error: null }),
      resend: async (payload) => { calls.push({ type: 'resend', payload }); return { data: {}, error: null }; },
      updateUser: async () => ({ data: {}, error: null }),
      // Two-step login (migration 031). state.factors holds what is set up;
      // code '000000' is the one the fake rejects, so tests can check that path.
      mfa: {
        listFactors: async () => ({ data: { totp: state.factors ?? [], phone: [] }, error: null }),
        enroll: async (options) => {
          calls.push({ type: 'mfaEnroll', options });
          return { data: { id: 'factor-1', totp: { qr_code: 'data:image/svg+xml;base64,PHN2Zy8+', secret: 'JBSWY3DPEHPK3PXP' } }, error: null };
        },
        challenge: async ({ factorId }) => ({ data: { id: 'challenge-1', factorId }, error: null }),
        verify: async ({ factorId, code }) => {
          calls.push({ type: 'mfaVerify', factorId, code });
          if (String(code) === '000000') return { data: null, error: { message: 'Invalid TOTP code entered' } };
          state.factors = [{ id: factorId, status: 'verified', friendly_name: 'Authenticator' }];
          state.session = { ...(state.session ?? {}), aal: 'aal2' };
          return { data: {}, error: null };
        },
        unenroll: async ({ factorId }) => { calls.push({ type: 'mfaUnenroll', factorId }); state.factors = []; return { data: {}, error: null }; },
        getAuthenticatorAssuranceLevel: async () => ({
          data: {
            currentLevel: state.session?.aal ?? 'aal1',
            nextLevel: (state.factors ?? []).some((f) => f.status === 'verified') ? 'aal2' : 'aal1',
          },
          error: null,
        }),
      },
    },
    functions: {
      invoke: async (name, { body } = {}) => {
        calls.push({ type: 'function', name, body });
        if (!rpc[name]) return { data: null, error: { message: `no fake for function ${name}` } };
        return { data: await rpc[name](body), error: null };
      },
    },
    storage: {
      from: (bucket) => ({
        getPublicUrl: (path) => ({ data: { publicUrl: `https://files.test/${bucket}/${path}` } }),
        upload: async (path, file) => { calls.push({ type: 'upload', bucket, path, size: file?.size }); return { data: { path }, error: null }; },
        createSignedUrl: async (path) => ({ data: { signedUrl: `https://files.test/signed/${bucket}/${path}` }, error: null }),
      }),
    },
  };

  return { client, calls, state, tables };
}

// -----------------------------------------------------------------------------
// App modules are cached after their first import, so they keep whichever client
// they were created with. To give every test a fresh backend we hand the app one
// stable proxy and point it at the current fake with useFake().
// -----------------------------------------------------------------------------

let current = null;

export const proxyClient = new Proxy({}, {
  get: (_target, property) => current.client[property],
});

/** Make `fake` the backend for the shared proxy client and install window.supabase. */
export function useFake(fake) {
  current = fake;
  globalThis.supabase = { createClient: () => proxyClient };
}

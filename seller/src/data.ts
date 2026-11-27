/** Real data from free, keyless public APIs, with a fixed fallback so the demo never breaks offline. */
async function getJson(url: string): Promise<any> {
  const r = await fetch(url, { signal: AbortSignal.timeout(4000) });
  if (!r.ok) throw new Error(`${url} -> ${r.status}`);
  return r.json();
}

export async function weather(city: string) {
  try {
    const g = await getJson(`https://geocoding-api.open-meteo.com/v1/search?name=${encodeURIComponent(city)}&count=1`);
    const p = g.results?.[0];
    if (!p) throw new Error("city not found");
    const f = await getJson(
      `https://api.open-meteo.com/v1/forecast?latitude=${p.latitude}&longitude=${p.longitude}` +
        `&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max&forecast_days=3&timezone=auto`,
    );
    const days = f.daily.time.map((d: string, i: number) => ({
      date: d, maxC: f.daily.temperature_2m_max[i], minC: f.daily.temperature_2m_min[i], rainChancePct: f.daily.precipitation_probability_max[i],
    }));
    return { city: p.name, country: p.country, forecast: days, source: "open-meteo.com" };
  } catch (e) {
    return { city, forecast: [{ date: "today", maxC: 14, minC: 7, rainChancePct: 30 }], source: "fallback", note: String(e) };
  }
}

export async function fxRate(pair: string) {
  const [from, to] = pair.toUpperCase().split(/[\/-]/);
  try {
    const j = await getJson(`https://api.frankfurter.app/latest?from=${from}&to=${to}`);
    return { pair: `${from}/${to}`, rate: j.rates[to], date: j.date, source: "frankfurter.app (ECB)" };
  } catch (e) {
    return { pair: `${from}/${to}`, rate: 1.08, source: "fallback", note: String(e) };
  }
}

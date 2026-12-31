import I18n, { i18n } from "discourse-i18n";

export function count(value) {
  return I18n.toNumber(value ?? 0, { precision: 0 });
}

export function label(key, options = {}) {
  return i18n(`personalized_feed.admin.${key}`, options);
}

export function percent(part, total) {
  if (!total) {
    return label("no_sample");
  }
  const value = (100 * part) / total;
  return label("percent", {
    value: I18n.toNumber(value, { precision: Number.isInteger(value) ? 0 : 1 }),
  });
}

export function ratio(part, total) {
  return total
    ? label("ratio", { part: count(part), total: count(total) })
    : label("no_sample");
}

export function duration(value, upperBound) {
  if (!value) {
    return label("no_sample");
  }
  const over = value === "over";
  const ms = over ? upperBound : value;
  const time =
    ms >= 1000
      ? label("seconds", { value: count(ms / 1000) })
      : label("milliseconds", { value: count(ms) });
  return label(over ? "over" : "at_most", { time });
}

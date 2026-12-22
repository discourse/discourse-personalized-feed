import { tracked } from "@glimmer/tracking";
import Service, { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { isTesting } from "discourse/lib/environment";
import getURL from "discourse/lib/get-url";

export default class PersonalizedFeedTracker extends Service {
  @service router;
  @service session;

  @tracked lastDismissed;
  queue = [];
  sent = new Set();
  flushTimer;

  #rows = new Map();
  #observer;

  #visibilityChanged = () => {
    for (const state of this.#rows.values()) {
      this.#schedule(state);
    }
    if (document.visibilityState === "hidden") {
      this.flush(true);
    }
  };

  #intersections = (entries) => {
    for (const entry of entries) {
      const state = this.#rows.get(entry.target);
      if (!state) {
        continue;
      }
      const visible = entry.isIntersecting && entry.intersectionRatio >= 0.5;
      if (visible !== state.visible) {
        state.visible = visible;
        this.#schedule(state);
      }
    }
  };

  willDestroy() {
    this.#disconnect();
    for (const state of this.#rows.values()) {
      clearTimeout(state.timer);
    }
    this.#rows.clear();
    clearTimeout(this.flushTimer);
    super.willDestroy(...arguments);
  }

  record(topicId, snapshot, kind) {
    if (!snapshot || !topicId) {
      return;
    }
    const key = `${snapshot}:${topicId}:${kind}`;
    if (this.sent.has(key)) {
      return;
    }
    this.sent.add(key);
    // Bound memory on long-lived tabs. Server-side updates remain idempotent.
    if (this.sent.size > 3000) {
      this.sent.delete(this.sent.values().next().value);
    }
    this.queue.push({ topic_id: topicId, snapshot, kind });
    if (!this.flushTimer) {
      this.flushTimer = setTimeout(() => this.flush(), 1500);
    }
  }

  flush(useBeacon = false) {
    clearTimeout(this.flushTimer);
    this.flushTimer = null;
    if (!this.queue.length) {
      return;
    }
    // XHRs are cancelled when the page is discarded; beacons survive it.
    if (useBeacon && !isTesting() && navigator.sendBeacon) {
      while (this.queue.length) {
        const data = new FormData();
        data.append("authenticity_token", this.session.csrfToken);
        this.queue.splice(0, 50).forEach((event) => {
          data.append("events[][topic_id]", event.topic_id);
          data.append("events[][snapshot]", event.snapshot);
          data.append("events[][kind]", event.kind);
        });
        navigator.sendBeacon(getURL("/personalized-feed/events"), data);
      }
      return;
    }
    const events = this.queue.splice(0, 50);
    ajax("/personalized-feed/events", {
      type: "POST",
      contentType: "application/json",
      data: JSON.stringify({ events }),
    }).catch(() => {});
    if (this.queue.length) {
      this.flushTimer = setTimeout(() => this.flush(), 1500);
    }
  }

  #schedule(state) {
    clearTimeout(state.timer);
    if (state.visible && document.visibilityState === "visible") {
      state.timer = setTimeout(() => {
        if (document.visibilityState === "visible") {
          this.record(state.topicId, state.snapshot, "exposed");
        }
      }, 1000);
    }
  }

  // Share one observer and one document listener across every loaded page.
  // A replacement snapshot must earn its own full second of visibility.
  observe(element, topicId, snapshot) {
    const row = element.closest(".topic-list-item") || element;
    const state = { topicId, snapshot, visible: false, timer: null };
    if (!this.#observer) {
      this.#observer = new IntersectionObserver(this.#intersections, {
        threshold: [0, 0.5],
      });
      document.addEventListener("visibilitychange", this.#visibilityChanged);
    }
    const previous = this.#rows.get(row);
    if (previous) {
      clearTimeout(previous.timer);
      this.#observer.unobserve(row);
    }
    this.#rows.set(row, state);
    this.#observer.observe(row);

    return () => {
      if (this.#rows.get(row) !== state) {
        return;
      }
      clearTimeout(state.timer);
      this.#observer.unobserve(row);
      this.#rows.delete(row);
      if (!this.#rows.size) {
        this.#disconnect();
        this.flush();
      }
    };
  }

  #disconnect() {
    this.#observer?.disconnect();
    this.#observer = null;
    document.removeEventListener("visibilitychange", this.#visibilityChanged);
  }

  async feedback(topicId, mode, refresh = true) {
    await ajax(`/personalized-feed/feedback/${topicId}`, {
      type: "PUT",
      data: { mode },
    });
    if (mode === "dismiss") {
      this.lastDismissed = topicId;
    } else if (mode === "undo" && this.lastDismissed === topicId) {
      this.lastDismissed = null;
    }
    if (refresh) {
      return this.router.refresh();
    }
  }
}

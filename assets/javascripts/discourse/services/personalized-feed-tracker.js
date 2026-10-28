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

  observe(element, topic) {
    const row = element.closest(".topic-list-item") || element;
    let timer;
    let visible = false;
    const cancel = () => {
      clearTimeout(timer);
      timer = null;
    };
    const schedule = () => {
      cancel();
      if (visible && document.visibilityState === "visible") {
        timer = setTimeout(() => {
          this.record(topic.id, topic.personalized_snapshot, "exposed");
        }, 1000);
      }
    };
    const visibilityChanged = () => {
      schedule();
      if (document.visibilityState === "hidden") {
        this.flush(true);
      }
    };
    const observer = new IntersectionObserver(
      ([entry]) => {
        visible = entry.isIntersecting && entry.intersectionRatio >= 0.5;
        schedule();
      },
      { threshold: [0, 0.5] }
    );
    observer.observe(row);
    document.addEventListener("visibilitychange", visibilityChanged);
    return () => {
      cancel();
      observer.disconnect();
      document.removeEventListener("visibilitychange", visibilityChanged);
      this.flush();
    };
  }

  async feedback(topicId, mode, refresh = true) {
    await ajax(`/personalized-feed/feedback/${topicId}`, {
      type: "PUT",
      data: { mode },
    });
    if (mode === "dismiss") {
      this.lastDismissed = topicId;
    } else if (mode === "undo") {
      this.lastDismissed = null;
    }
    if (refresh) {
      return this.router.refresh();
    }
  }
}

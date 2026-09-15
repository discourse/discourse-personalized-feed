import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";

module("Unit | Service | personalized-feed-tracker", function (hooks) {
  setupTest(hooks);

  test("records visible rows only after sustained exposure, then deduplicates", function (assert) {
    const tracker = this.owner.lookup("service:personalized-feed-tracker");
    const clock = sinon.useFakeTimers();
    let callback;
    const observe = sinon.stub();
    const disconnect = sinon.stub();
    const observer = sinon
      .stub(window, "IntersectionObserver")
      .callsFake(function (cb) {
        callback = cb;
        return { observe, disconnect };
      });
    const visibility = sinon
      .stub(document, "visibilityState")
      .get(() => "visible");
    const row = document.createElement("div");
    const topic = { id: 42, personalized_snapshot: "snapshot" };
    const cleanup = tracker.observe(row, topic);
    const flush = sinon.stub(tracker, "flush");
    try {
      callback([{ isIntersecting: true, intersectionRatio: 0.75 }]);
      clock.tick(500);
      assert.strictEqual(
        tracker.queue.length,
        0,
        "brief visibility is not exposure"
      );
      callback([{ isIntersecting: false, intersectionRatio: 0 }]);
      clock.tick(1000);
      assert.strictEqual(tracker.queue.length, 0, "leaving cancels the timer");
      callback([{ isIntersecting: true, intersectionRatio: 0.75 }]);
      clock.tick(1000);
      assert.strictEqual(tracker.queue.length, 1);
      tracker.record(42, "snapshot", "exposed");
      assert.strictEqual(
        tracker.queue.length,
        1,
        "deduplicated in this session"
      );
      assert.strictEqual(tracker.queue[0].kind, "exposed");
      cleanup();
      assert.true(disconnect.calledOnce);
    } finally {
      flush.restore();
      visibility.restore();
      observer.restore();
      clock.restore();
    }
  });
});

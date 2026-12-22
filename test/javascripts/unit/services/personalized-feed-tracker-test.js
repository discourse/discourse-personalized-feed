import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";

function visibility(target, intersectionRatio) {
  return { target, intersectionRatio, isIntersecting: intersectionRatio > 0 };
}

module("Unit | Service | personalized-feed-tracker", function (hooks) {
  setupTest(hooks);

  hooks.beforeEach(function () {
    this.tracker = this.owner.lookup("service:personalized-feed-tracker");
    this.sandbox = sinon.createSandbox();
    this.clock = this.sandbox.useFakeTimers();
    this.tab = "visible";
    this.sandbox.stub(document, "visibilityState").get(() => this.tab);
    this.flush = this.sandbox.stub(this.tracker, "flush");
    this.observer = {
      observe: this.sandbox.stub(),
      unobserve: this.sandbox.stub(),
      disconnect: this.sandbox.stub(),
    };
    const setup = (callback) => {
      this.notify = callback;
      return this.observer;
    };
    this.construct = this.sandbox
      .stub(window, "IntersectionObserver")
      .callsFake(function (callback) {
        return setup(callback);
      });
    this.row = document.createElement("div");
    this.cleanup = this.tracker.observe(this.row, 42, "snapshot");
  });

  hooks.afterEach(function () {
    this.cleanup();
    this.sandbox.restore();
  });

  test("requires a continuous second at half visibility and deduplicates exposures", function (assert) {
    this.notify([visibility(this.row, 0.49)]);
    this.clock.tick(1000);
    this.notify([visibility(this.row, 0.75)]);
    this.clock.tick(500);
    this.notify([visibility(this.row, 0)]);
    this.clock.tick(1000);
    assert.strictEqual(this.tracker.queue.length, 0);
    this.notify([visibility(this.row, 0.5)]);
    this.clock.tick(1000);
    this.tracker.record(42, "snapshot", "exposed");
    assert.deepEqual(this.tracker.queue, [
      { topic_id: 42, snapshot: "snapshot", kind: "exposed" },
    ]);
    this.cleanup();
    assert.true(this.observer.disconnect.calledOnce);
  });

  test("uses the latest entry for every row in a scroll batch", function (assert) {
    const second = document.createElement("div");
    const remove = this.tracker.observe(second, 43, "snapshot");
    assert.true(this.construct.calledOnce);
    this.notify([
      visibility(this.row, 1),
      visibility(second, 0.8),
      visibility(this.row, 0),
    ]);
    this.clock.tick(1000);
    assert.deepEqual(this.tracker.queue, [
      { topic_id: 43, snapshot: "snapshot", kind: "exposed" },
    ]);
    remove();
    assert.true(this.observer.unobserve.calledWith(second));
    assert.true(this.observer.disconnect.notCalled);
    assert.true(this.flush.notCalled);
  });

  test("leaving the active tab resets exposure and flushes queued events once", function (assert) {
    this.notify([visibility(this.row, 1)]);
    this.clock.tick(900);
    this.tab = "hidden";
    document.dispatchEvent(new Event("visibilitychange"));
    this.clock.tick(1000);
    assert.true(this.flush.calledOnceWith(true));
    this.tab = "visible";
    document.dispatchEvent(new Event("visibilitychange"));
    this.clock.tick(999);
    assert.strictEqual(this.tracker.queue.length, 0);
    this.clock.tick(1);
    assert.strictEqual(this.tracker.queue.length, 1);
  });

  test("a reused topic row cannot transfer time to its next snapshot", function (assert) {
    this.notify([visibility(this.row, 1)]);
    this.clock.tick(980);
    const remove = this.tracker.observe(this.row, 42, "replacement");
    this.cleanup();
    this.notify([visibility(this.row, 1)]);
    this.clock.tick(50);
    assert.strictEqual(this.tracker.queue.length, 0);
    this.clock.tick(950);
    assert.deepEqual(this.tracker.queue, [
      { topic_id: 42, snapshot: "replacement", kind: "exposed" },
    ]);
    remove();
    this.notify([visibility(this.row, 1)]);
    this.clock.tick(1000);
    assert.strictEqual(this.tracker.queue.length, 1);
  });
});

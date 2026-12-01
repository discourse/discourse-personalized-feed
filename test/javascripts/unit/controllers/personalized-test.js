import EmberObject from "@ember/object";
import { settled } from "@ember/test-helpers";
import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";
import pretender, { response } from "discourse/tests/helpers/create-pretender";

module("Unit | Controller | personalized", function (hooks) {
  setupTest(hooks);

  hooks.beforeEach(function () {
    this.controller = this.owner.lookup("controller:personalized");
    this.controller.model = EmberObject.create({
      topics: [],
      personalizedFeedPreferences: { preparation_status: "pending" },
    });
    this.refresh = sinon.stub(this.controller.router, "refresh");
  });

  hooks.afterEach(function () {
    this.controller.stopPreparation();
    this.refresh.restore();
  });

  test("leaving cancels a scheduled status request", async function (assert) {
    let requests = 0;
    pretender.get("/personalized-feed/status.json", () => {
      requests++;
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    const route = this.owner.lookup("route:personalized");
    route.controller = this.controller;
    route.deactivate();
    await settled();

    assert.strictEqual(requests, 0);
    assert.false(this.refresh.called);
  });

  test("ignores an in-flight response after leaving the route", async function (assert) {
    const originalPreferences =
      this.controller.model.personalizedFeedPreferences;
    pretender.get("/personalized-feed/status.json", () => {
      this.controller.stopPreparation({ reset: true });
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    await settled();

    assert.strictEqual(
      this.controller.model.personalizedFeedPreferences,
      originalPreferences
    );
    assert.false(this.refresh.called);
  });

  test("a refresh during a retry re-enables the retry button", async function (assert) {
    pretender.post("/personalized-feed/prepare.json", () => {
      this.controller.startPreparation();
      return response({});
    });
    pretender.get("/personalized-feed/status.json", () =>
      response({ preparation_status: "ready" })
    );

    this.controller.retryPreparation();
    await settled();

    assert.false(this.controller.retryingPreparation);
  });

  test("does not replace topics delivered while a status request is in flight", async function (assert) {
    pretender.get("/personalized-feed/status.json", () => {
      this.controller.model.set("topics", [{ id: 42 }]);
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    await settled();

    assert.false(this.refresh.called);
    assert.deepEqual(this.controller.model.topics, [{ id: 42 }]);
  });

  test("MessageBus completion offers recommendations without refreshing a popular feed", async function (assert) {
    this.controller.currentUser = { id: 42 };
    this.controller.model.set("topics", [
      { id: 1, personalized_reasons: [{ kind: "popular" }] },
    ]);
    const subscribe = sinon.stub(this.controller.messageBus, "subscribe");
    const unsubscribe = sinon.stub(this.controller.messageBus, "unsubscribe");
    pretender.get("/personalized-feed/status.json", () =>
      response({ preparation_status: "ready" })
    );
    try {
      this.controller.startPreparation();
      await subscribe.firstCall.args[1]({});
      await settled();
      assert.true(
        this.controller.recommendationsReady,
        "the prepared recommendations are offered"
      );
      assert.false(this.refresh.called, "the populated list is left in place");
    } finally {
      subscribe.restore();
      unsubscribe.restore();
    }
  });

  test("MessageBus completion refreshes the native list and leaving unsubscribes", async function (assert) {
    this.controller.currentUser = { id: 42 };
    const subscribe = sinon.stub(this.controller.messageBus, "subscribe");
    const unsubscribe = sinon.stub(this.controller.messageBus, "unsubscribe");
    pretender.get("/personalized-feed/status.json", () =>
      response({ preparation_status: "ready" })
    );
    try {
      this.controller.startPreparation();
      assert.strictEqual(subscribe.firstCall.args[0], "/personalized-feed/42");
      await subscribe.firstCall.args[1]({});
      await settled();
      assert.true(this.refresh.calledOnce);
      this.controller.stopPreparation();
      assert.true(
        unsubscribe.calledWith(
          "/personalized-feed/42",
          subscribe.firstCall.args[1]
        )
      );
    } finally {
      subscribe.restore();
      unsubscribe.restore();
    }
  });
});

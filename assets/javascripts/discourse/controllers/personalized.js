import Controller from "@ember/controller";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import BulkSelectHelper from "discourse/lib/bulk-select-helper";
import PersonalizedFeedInterestsModal from "../components/personalized-feed-interests-modal";

export default class PersonalizedController extends Controller {
  @service currentUser;
  @service modal;
  @service router;

  bulkSelectHelper = new BulkSelectHelper(this);

  get canBulkSelect() {
    return this.currentUser?.canManageTopic;
  }

  @action
  async tuneFeed() {
    await this.modal.show(PersonalizedFeedInterestsModal);
    this.router.refresh();
  }

  @action
  trackTopicClick(event) {
    const link = event.target.closest(".raw-topic-link, a.title");
    const topicId = link?.closest("[data-topic-id]")?.dataset.topicId;

    if (!topicId) {
      return;
    }

    // Fire-and-forget: attribution must never delay or block navigation.
    ajax("/personalized-feed/impressions/click", {
      type: "POST",
      data: { topic_id: topicId },
    }).catch(() => {});
  }
}

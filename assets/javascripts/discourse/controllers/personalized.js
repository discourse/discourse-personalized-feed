import Controller from "@ember/controller";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { popupAjaxError } from "discourse/lib/ajax-error";
import BulkSelectHelper from "discourse/lib/bulk-select-helper";
import PersonalizedFeedPreferencesModal from "../components/personalized-feed-preferences-modal";

export default class PersonalizedController extends Controller {
  @service currentUser;
  @service modal;
  @service router;
  @service personalizedFeedTracker;

  bulkSelectHelper = new BulkSelectHelper(this);

  get canBulkSelect() {
    return this.currentUser?.canManageTopic;
  }

  get statusMessage() {
    const preferences = this.model?.personalizedFeedPreferences;
    if (preferences?.personalization_disabled) {
      return "personalized_feed.disabled_notice";
    }
    if (preferences?.embeddings_available === false) {
      return "personalized_feed.fallback";
    }
  }

  @action
  async tuneFeed() {
    await this.modal.show(PersonalizedFeedPreferencesModal);
    this.router.refresh();
  }

  @action
  trackTopicClick(event) {
    if (event.type === "auxclick" && event.button !== 1) {
      return;
    }
    const link = event.target.closest(".raw-topic-link, a.title");
    const evidence = link
      ?.closest(".topic-list-item")
      ?.querySelector("[data-pf-topic-id]");
    if (evidence) {
      this.personalizedFeedTracker.record(
        Number(evidence.dataset.pfTopicId),
        evidence.dataset.pfSnapshot,
        "opened"
      );
      this.personalizedFeedTracker.flush();
    }
  }

  @action
  async undoDismiss() {
    try {
      await this.personalizedFeedTracker.feedback(
        this.personalizedFeedTracker.lastDismissed,
        "undo"
      );
    } catch (error) {
      popupAjaxError(error);
    }
  }
}

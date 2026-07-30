import Controller from "@ember/controller";
import { action } from "@ember/object";
import { service } from "@ember/service";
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
}

/** Only the personalized list includes a recommendation explanation. */
export type PersonalizedReason =
  | {
      kind: "semantic" | "collaborative" | "participants" | "category" | "tag";
      seed_title: string;
    }
  | { kind: "fresh" | "followed" | "popular" };

/** Background preparation state at the time the list was built. */
export interface PersonalizedFeedStatus {
  preparation_status:
    | "ready"
    | "pending"
    | "failed"
    | "no_history"
    | "no_matches";
  /** Unix seconds, or null before the first preparation. */
  prepared_at: number | null;
}

declare module "discourse/models/topic" {
  interface TopicFields {
    personalized_reasons?: PersonalizedReason[];
    personalized_snapshot?: string;
  }
}

declare module "discourse/models/topic-list" {
  interface TopicListData {
    /** Sent only on a fresh first page of the personalized list. */
    personalized_feed_status?: PersonalizedFeedStatus;
  }

  interface TopicListFields {
    /** Updated in place while a reader waits for a background job. */
    personalizedFeedStatus?: PersonalizedFeedStatus | null;
    /** Translation key for pagination failures. Existing rows stay visible. */
    personalizedFeedPageError?: string;
  }
}

declare module "discourse/models/user" {
  interface UserFields {
    /** Added by the current user serializer when the plugin is enabled. */
    can_use_personalized_feed?: boolean;
  }
}

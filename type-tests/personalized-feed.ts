import type { TopicFields } from "discourse/models/topic";
import type {
  TopicListData,
  TopicListFields,
} from "discourse/models/topic-list";
import type { UserFields } from "discourse/models/user";

type Assert<T extends true> = T;
type Equal<A, B> =
  (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2
    ? true
    : false;

type Status = {
  preparation_status:
    | "ready"
    | "pending"
    | "failed"
    | "no_history"
    | "no_matches";
  prepared_at: number | null;
};

type Reason =
  | {
      kind: "semantic" | "collaborative" | "participants" | "tag" | "category";
      seed_title: string;
    }
  | { kind: "fresh" | "popular" | "followed" };

export type FeedModelFields = [
  Assert<Equal<TopicFields["personalized_reasons"], Reason[] | undefined>>,
  Assert<Equal<TopicFields["personalized_snapshot"], string | undefined>>,
  Assert<Equal<TopicListData["personalized_feed_status"], Status | undefined>>,
  Assert<
    Equal<TopicListFields["personalizedFeedStatus"], Status | null | undefined>
  >,
  Assert<Equal<UserFields["can_use_personalized_feed"], boolean | undefined>>,
];

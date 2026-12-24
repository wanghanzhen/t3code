import type { AssistantCitation } from "@t3tools/contracts/assistantCitations";
import { withAssistantCitationComment } from "@t3tools/shared/assistantCitations";
import { useGT } from "gt-react";
import { useEffect, useEffectEvent, useId, useRef, useState } from "react";
import type { AssistantCitationSourceAnchor } from "~/lib/assistantTextSelection";
import { useOwnerWindow } from "../../lib/ownerWindow";
import { Popover, PopoverPopup, PopoverTrigger } from "../ui/popover";
import {
  AssistantCitationCommentEditor,
  type AssistantCitationCommentEditorHandle,
} from "./AssistantCitationCommentEditor";
import { resolveCommentAnchorRect, saveOffset } from "./AssistantCitationChip";
import { observeAssistantCitationCommentSource } from "./AssistantCitationSource";
import { composerFloatingLayerProps } from "./composerEventScope";

/** 尚未插入输入框的引用所对应的评论编辑框。 */
export function AssistantPendingCitationComment({
  citation,
  sourceAnchor,
  onSave,
  onSaveAndSend,
  onCancel,
}: {
  citation: AssistantCitation;
  sourceAnchor: AssistantCitationSourceAnchor;
  onSave: (citation: AssistantCitation) => boolean;
  onSaveAndSend?: (citation: AssistantCitation) => boolean;
  onCancel: () => void;
}) {
  const gt = useGT();
  const view = useOwnerWindow();
  const commentInputRef = useRef<HTMLTextAreaElement>(null);
  const commentPopupRef = useRef<HTMLDivElement>(null);
  const editorRef = useRef<AssistantCitationCommentEditorHandle>(null);
  const anchorName = `--citation-${useId()}`;
  const [voiceSetupOpen, setVoiceSetupOpen] = useState(false);

  const onSourceUnavailable = useEffectEvent(() => onCancel());

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- 监听被引用的 DOM 来源，来源消失时关闭待保存评论框
  useEffect(() => {
    const stopObserving = observeAssistantCitationCommentSource({
      anchor: sourceAnchor,
      anchorName,
      citation,
      onUnavailable: onSourceUnavailable,
    });
    const { viewport } = sourceAnchor;
    const checkInView = () => {
      const rect = resolveCommentAnchorRect(sourceAnchor);
      const bounds = viewport.getBoundingClientRect();
      if (rect.bottom <= bounds.top || rect.top >= bounds.bottom) onSourceUnavailable();
    };
    checkInView();
    viewport.addEventListener("scroll", checkInView, { capture: true, passive: true });
    return () => {
      viewport.removeEventListener("scroll", checkInView, { capture: true });
      stopObserving();
    };
  }, [anchorName, citation, sourceAnchor]);

  const settleOnClose = (reason: string): boolean => {
    if (reason === "escape-key") {
      if (editorRef.current?.confirmDiscard()) return false;
      editorRef.current?.cancelDictation();
      return true;
    }
    const finishing = editorRef.current?.finish(() => onCancel());
    return !finishing;
  };

  const popupAnchor = {
    contextElement: sourceAnchor.clickedAt
      ? (sourceAnchor.source.closest("[data-timeline-root]") ?? sourceAnchor.source)
      : sourceAnchor.source,
    getBoundingClientRect: () => resolveCommentAnchorRect(sourceAnchor),
  };

  const save = (comment: string) => withAssistantCitationComment(citation, comment);

  return (
    <Popover
      open={!voiceSetupOpen}
      onOpenChange={(open, eventDetails) => {
        if (open || voiceSetupOpen) return;
        if (!settleOnClose(eventDetails.reason)) {
          eventDetails.cancel();
          return;
        }
        onCancel();
      }}
    >
      <PopoverTrigger
        render={
          <span aria-hidden="true" className="pointer-events-none fixed top-0 left-0 size-0" />
        }
      />
      <PopoverPopup
        keepMounted
        {...composerFloatingLayerProps}
        side={sourceAnchor.clickedAt ? "top" : "bottom"}
        align="end"
        alignOffset={
          sourceAnchor.clickedAt ? () => -(saveOffset(commentPopupRef.current)?.x ?? 0) : undefined
        }
        sideOffset={
          sourceAnchor.clickedAt
            ? ({ side, positioner }) => {
                const offset = saveOffset(commentPopupRef.current);
                if (!offset || side !== "top") return 4;
                const right = resolveCommentAnchorRect(sourceAnchor).right + offset.x;
                return right > view.innerWidth - 8 || right - positioner.width < 8 ? 4 : -offset.y;
              }
            : undefined
        }
        anchor={popupAnchor}
        scrollAnchor={{ element: sourceAnchor.source, name: anchorName }}
        initialFocus={() => {
          const input = commentInputRef.current;
          if (input) {
            input.focus({ preventScroll: true });
            input.setSelectionRange(input.value.length, input.value.length);
            input.scrollTop = input.scrollHeight;
          }
          return false;
        }}
        finalFocus={() => false}
        ref={commentPopupRef}
        aria-label={gt`Add comment to citation`}
        width="md"
        padding="compact"
        onPointerDown={(event) => event.stopPropagation()}
      >
        <AssistantCitationCommentEditor
          citation={citation}
          inputRef={commentInputRef}
          editorRef={editorRef}
          onVoiceSetupOpenChange={setVoiceSetupOpen}
          onSubmit={(comment) => {
            if (!onSave(save(comment))) return false;
            onCancel();
            return true;
          }}
          {...(onSaveAndSend
            ? {
                onSubmitAndSend: (comment: string) => {
                  if (!onSaveAndSend(save(comment))) return false;
                  onCancel();
                  return true;
                },
              }
            : {})}
          onCancel={onCancel}
        />
      </PopoverPopup>
    </Popover>
  );
}

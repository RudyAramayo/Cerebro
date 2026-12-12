#!/usr/bin/env python3
"""Check Main AI's wiring; ROBConversationTranscriptRuntimeTests exercises actual AppKit layout."""

from pathlib import Path


def main():
    source = (Path(__file__).resolve().parents[1] / "Cerebro/ROBMainViewController.mm").read_text()
    assert "self.bubbleLabel = ROBConversationWrappingLabel();" in source
    assert "self.conversationSizingLabel = ROBConversationWrappingLabel();" in source
    assert "[self.bubbleBackgroundView addSubview:self.bubbleLabel];" in source
    assert "[self.bubbleBackgroundView setAccessibilityElement:NO];" in source
    assert "tableViewColumnDidResize:" in source and "noteHeightOfRowsWithIndexesChanged:" in source
    print("Main AI uses the native wrapping field for measurement and rendering and reflows on resize")


if __name__ == "__main__":
    main()

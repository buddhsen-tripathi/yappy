"""The understanding model: a small text encoder with a label for every word and a route for the whole.

Per word (first sub-token of each word): keep or delete, the punctuation after it, its first letter.
For the utterance (first token): the route. These are the labels ``schema.Edit`` and ``Gold.route`` carry;
spoken symbols, argument pointers and command retrieval come next.
"""

from __future__ import annotations

import torch
from torch import nn

from yappy.intent.schema import PUNCT, ROUTES

CASES = ("", "upper", "lower")
# Slices of the token logits, in order.
HEADS = {"keep": 2, "punct": len(PUNCT), "case": len(CASES)}


class IntentModel(nn.Module):
    def __init__(self, base: str):
        super().__init__()
        from transformers import AutoModel

        # Eager attention traces to plain matmuls, which is what CoreML and the Neural Engine run best.
        self.encoder = AutoModel.from_pretrained(base, attn_implementation="eager")
        hidden = self.encoder.config.hidden_size
        self.token = nn.Linear(hidden, sum(HEADS.values()))
        self.route = nn.Linear(hidden, len(ROUTES))

    def forward(self, input_ids: torch.Tensor, attention_mask: torch.Tensor,
                own_masks: bool = True) -> tuple[torch.Tensor, torch.Tensor]:
        mask = self.masks(attention_mask) if own_masks else attention_mask
        x = self.encoder(input_ids=input_ids, attention_mask=mask).last_hidden_state
        return self.token(x), self.route(x[:, 0])

    def masks(self, attention_mask: torch.Tensor):
        """Additive attention masks built from plain tensor ops, so they trace and convert to CoreML
        (transformers' own mask helpers don't). The default path (``own_masks=False``) is the reference."""
        n = attention_mask.shape[1]
        full = ((1.0 - attention_mask[:, None, None, :].float()) * -1e4).expand(-1, 1, n, n)
        config = self.encoder.config
        if "sliding_attention" not in (getattr(config, "layer_types", None) or ()):
            return full
        i = torch.arange(n)
        outside = ((i[None, :] - i[:, None]).abs() > config.sliding_window).float() * -1e4
        return {"full_attention": full, "sliding_attention": full + outside}

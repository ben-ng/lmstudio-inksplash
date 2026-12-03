"""Write the placeholder GGUF that LM Studio indexes as the InkSplash Inkling 2 Mini model.

It carries Inkling's real tokenizer (o200k-style BPE, 200058 tokens) and chat template, so LM Studio's
token counting and template rendering match the real model.

  uv run --no-project --with gguf --with numpy python make_placeholder.py TOKENIZER_DIR OUT.gguf [CTX]   (install.sh runs this)

Writes two files:
  OUT.gguf       metadata only, NO tensors. LM Studio indexes it; a stock llama-server refuses to load
                 it, so if the stock runtime is ever selected for GGUF the load fails loudly instead of
                 returning noise. The InkSplash shim recognises it by the suffix `.inksplash.gguf`.
  OUT.gguf.meta  the same metadata plus random weights for a 1-layer, 32-wide llama. Only the shim's
                 CPU metadata llama-server loads it (for /props, /tokenize, /apply-template).
"""
import json, sys
import numpy as np
import gguf

tok_dir, out = sys.argv[1], sys.argv[2]
ctx = int(sys.argv[3]) if len(sys.argv) > 3 else 65536
t = json.load(open(f"{tok_dir}/tokenizer.json"))
template = open(f"{tok_dir}/chat_template.jinja").read()

vocab = t["model"]["vocab"]
added = {a["id"]: a for a in t["added_tokens"]}
n_vocab = max(max(vocab.values()), max(added)) + 1
tokens = [None] * n_vocab
types = [gguf.TokenType.NORMAL] * n_vocab
for s, i in vocab.items():
    tokens[i] = s
for i, a in added.items():
    tokens[i] = a["content"]
    types[i] = gguf.TokenType.CONTROL if a.get("special") else gguf.TokenType.USER_DEFINED
for i in range(n_vocab):
    if tokens[i] is None:
        tokens[i] = f"[PAD{i}]"; types[i] = gguf.TokenType.UNUSED
merges = [m if isinstance(m, str) else " ".join(m) for m in t["model"]["merges"]]

E, F, H, L = 32, 64, 2, 1


def write(path, with_tensors):
    w = gguf.GGUFWriter(path, "llama")
    w.add_name("Inkling 2 Mini (InkSplash)")
    w.add_basename("Inkling-2-Mini-InkSplash")
    w.add_description("Placeholder: served by the InkSplash runtime (speculative decoding, MLX affine 4-bit)")
    w.add_context_length(ctx)
    w.add_embedding_length(E)
    w.add_block_count(L)
    w.add_feed_forward_length(F)
    w.add_head_count(H)
    w.add_head_count_kv(H)
    w.add_rope_dimension_count(E // H)
    w.add_layer_norm_rms_eps(1e-5)
    w.add_file_type(gguf.LlamaFileType.ALL_F32)
    w.add_tokenizer_model("gpt2")
    w.add_tokenizer_pre("gpt-4o")
    w.add_token_list(tokens)
    w.add_token_types(types)
    w.add_token_merges(merges)
    w.add_bos_token_id(200028)          # <|begin_of_text|>
    w.add_eos_token_id(200006)          # <|content_model_end_sampling|>
    w.add_pad_token_id(199999)          # <|endoftext|>
    w.add_add_bos_token(False)
    w.add_chat_template(template)
    w.add_string("inksplash.placeholder", "true")
    if with_tensors:
        rng = np.random.default_rng(0)

        def r(*shape):
            return (rng.standard_normal(shape) * 0.02).astype(np.float32)

        w.add_tensor("token_embd.weight", r(n_vocab, E))
        w.add_tensor("output_norm.weight", np.ones(E, np.float32))
        w.add_tensor("output.weight", r(n_vocab, E))
        for b in range(L):
            p = f"blk.{b}."
            w.add_tensor(p + "attn_norm.weight", np.ones(E, np.float32))
            w.add_tensor(p + "attn_q.weight", r(E, E))
            w.add_tensor(p + "attn_k.weight", r(E, E))
            w.add_tensor(p + "attn_v.weight", r(E, E))
            w.add_tensor(p + "attn_output.weight", r(E, E))
            w.add_tensor(p + "ffn_norm.weight", np.ones(E, np.float32))
            w.add_tensor(p + "ffn_gate.weight", r(F, E))
            w.add_tensor(p + "ffn_up.weight", r(F, E))
            w.add_tensor(p + "ffn_down.weight", r(E, F))
    w.write_header_to_file()
    w.write_kv_data_to_file()
    w.write_tensors_to_file()
    w.close()


write(out, False)
write(out + ".meta", True)
print(out, n_vocab, "tokens", len(merges), "merges")

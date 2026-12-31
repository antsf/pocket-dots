# decoder.onnx

The small half of [MobileSAM](https://github.com/ChaoningZhang/MobileSAM): it
turns a point on the screen into the outline of what is there. `peel install`
puts it next to the big half (28 MB, which it downloads and checks).

MobileSAM is by Chaoning Zhang et al., after Segment Anything by Meta AI, and
under the Apache License 2.0, which is in `LICENSE` here. The export to ONNX is
[Acly's](https://huggingface.co/Acly/MobileSAM), `sam_mask_decoder_multi.onnx`.

What was changed in this one, so that it answers in 25 ms instead of 87 (one core
of a laptop i5), and takes 4.8 MB instead of 16.5:

- it ends in the 256 px masks: the last part, which made them as big as the
  picture, is gone (the edge is refined later, with the picture itself);
- it looks at 36 rows out of 64: the model wants a square, it is given the screen
  at 16:9 whatever its shape is, and the other 28 were padding;
- the weights of its matrix products are in 8 bits.

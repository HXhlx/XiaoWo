# Speaches CPU image with the CJK stripping bug removed.
# The published latest-cpu image uses an emoji regex range U+24C2-U+1F251,
# which covers all CJK. Upstream master dropped the range; this sed applies the
# same one-line fix to the released image without replacing the whole module.
FROM ghcr.io/speaches-ai/speaches:latest-cpu

RUN sed -i '/U000024c2/d' /home/ubuntu/speaches/src/speaches/text_utils.py

import 'package:auto_size_text/auto_size_text.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';

Widget getConnectionPageTitle(BuildContext context, bool isWeb) {
  return Row(
    children: [
      Expanded(
          child: Row(
        children: [
          // 注意：Flexible 必须直接作为 Row 的子节点，外面不能套 Container/Padding，
          // 否则 Flexible 的父级不是 Flex，会抛
          // "BoxParentData is not a subtype of FlexParentData"，整块渲染成灰块。
          Flexible(
            child: AutoSizeText(
              translate('Control Remote Desktop'),
              maxLines: 1,
              minFontSize: 12,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.merge(TextStyle(height: 1)),
            ).marginOnly(right: 4),
          ),
          Tooltip(
            waitDuration: Duration(milliseconds: 300),
            preferBelow: true,
            verticalOffset: 8,
            message: translate(isWeb ? "web_id_input_tip" : "id_input_tip"),
            child: Icon(
              Icons.help_outline_outlined,
              size: 16,
              color: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.color
                  ?.withOpacity(0.5),
            ),
          ),
        ],
      )),
    ],
  );
}

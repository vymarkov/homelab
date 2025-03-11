FROM localtonet/localtonet

ADD ./docker-entrypoint.sh /docker-entrypoint.sh

ENTRYPOINT ["bash"]
CMD ["/docker-entrypoint.sh"]
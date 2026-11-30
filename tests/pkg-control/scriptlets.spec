%post
dkms add -m gc573 -v %{version} -q || :
dkms build -m gc573 -v %{version} -q
dkms install -m gc573 -v %{version} -q

%preun
dkms remove -m gc573 -v %{version} -q --all || :

